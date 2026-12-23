# frozen_string_literal: true

describe 'Sign-in session' do
  let(:account) { create(:account) }
  let(:password) { 'strong_password' }
  let(:user) { create(:user, account:, password:) }
  let(:remember_cookie) { User.rememberable_options.fetch(:key) }

  def force_2fa(for_account = account)
    create(:account_config, account: for_account, key: AccountConfig::FORCE_MFA, value: true)
  end

  def add_code(for_user = user)
    for_user.update!(otp_required_for_login: true, otp_secret: User.generate_otp_secret)
  end

  def sign_in_with_password(email: user.email, with: password, code: nil)
    post user_session_path, params: { user: { email:, password: with, otp_attempt: code }.compact }

    # A refused sign-in shows the form again (422); an accepted one goes to the page asked for before.
    expect(response).to have_http_status(:see_other)
  end

  def close_browser
    (cookies.to_hash.keys - [remember_cookie]).each { |name| cookies.delete(name) }
  end

  def expect_signed_in
    get settings_profile_index_path

    expect(response).to have_http_status(:ok)
  end

  def expect_signed_out
    get settings_profile_index_path

    expect(response).to redirect_to(new_user_session_path)
  end

  describe 'when the account forces 2FA and the user has no code' do
    before { force_2fa }

    it 'sends every signed-in page to the 2FA setup page, with no redirect loop' do
      template = create(:template, account:, author: user)
      submission = create(:submission, :with_submitters, template:, created_by_user: user)

      sign_in_with_password

      [
        root_path, settings_profile_index_path, settings_users_path, settings_api_index_path, settings_account_path,
        template_path(template), submission_path(submission), submissions_path, '/new', console_redirect_index_path,
        submissions_preview_path(submission.slug), start_form_path(template.slug)
      ].each do |path|
        get path

        expect(response).to redirect_to(mfa_setup_path), path
      end

      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Setup 2FA')
    end

    it 'refuses changes' do
      sign_in_with_password

      expect do
        post account_configs_path, params: { account_config: { key: AccountConfig::FORCE_MFA, value: '0' } }
      end.not_to(change { AccountConfig.find_by(account:, key: AccountConfig::FORCE_MFA).value })

      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(mfa_setup_path)
    end

    it 'answers a JSON request with a refusal instead of a page' do
      sign_in_with_password

      get settings_users_path(format: :json)

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq('error' => 'Setup 2FA to continue.')
    end

    it 'applies the check to every ApplicationController page except setup and the Devise pages' do
      unchecked = ApplicationController.descendants.reject do |controller|
        controller._process_action_callbacks.map(&:filter).include?(:redirect_to_mfa_setup)
      end

      expect(unchecked).to eq([MfaSetupController])
    end

    it 'lets the user sign out' do
      sign_in_with_password

      delete destroy_user_session_path

      expect(response).to redirect_to(root_path)
      expect_signed_out
    end

    it 'opens everything once the code is set up' do
      sign_in_with_password

      get mfa_setup_path
      post mfa_setup_path, params: { otp_attempt: user.reload.current_otp }

      expect(response).to redirect_to(settings_profile_index_path)
      expect_signed_in
    end

    it 'gives the browser session no API or file access' do
      template = create(:template, account:, author: user)
      blob = template.documents_attachments.first.blob

      sign_in_with_password

      get '/api/templates'
      expect(response).to have_http_status(:unauthorized)

      get '/api/user'
      expect(response).to have_http_status(:unauthorized)

      head ActiveStorage::Blob.proxy_path(blob)
      expect(response).to have_http_status(:forbidden)

      head ActiveStorage::Blob.proxy_path(blob, expires_at: 1.minute.ago)
      expect(response).to have_http_status(:forbidden)

      head ActiveStorage::Blob.proxy_path(blob, expires_at: 1.hour.from_now)
      expect(response).to have_http_status(:ok)
    end

    it 'leaves API and MCP token access unchanged' do
      create(:account_config, account:, key: AccountConfig::ENABLE_MCP_KEY, value: true)
      mcp_token = user.mcp_tokens.create!(name: 'Test')

      sign_in_with_password

      get '/api/user', headers: { 'x-auth-token': user.access_token.token }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['id']).to eq(user.id)

      post '/mcp', params: { jsonrpc: '2.0', id: 1, method: 'ping' }.to_json,
                   headers: { Authorization: "Bearer #{mcp_token.token}", 'Content-Type': 'application/json' }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['result']).to eq({})
    end

    it "keeps signers' own links and unexpired file links open to people who are not signed in" do
      template = create(:template, account:, author: user)
      submission = create(:submission, :with_submitters, template:, created_by_user: user)

      get submit_form_path(submission.submitters.first.slug)
      expect(response).to have_http_status(:ok)

      head ActiveStorage::Blob.proxy_path(template.documents_attachments.first.blob, expires_at: 1.hour.from_now)
      expect(response).to have_http_status(:ok)
    end

    it 'still applies while viewing as the testing user, and sets the code on the real user' do
      AccountConfig.where(account:).delete_all
      sign_in_with_password
      post testing_account_path
      force_2fa

      testing_user = User.find_by!(account: account.testing_accounts)

      get root_path
      expect(response).to redirect_to(mfa_setup_path)

      get mfa_setup_path
      expect(response).to have_http_status(:ok)
      expect(user.reload.otp_secret).to be_present
      expect(testing_user.reload.otp_secret).to be_nil
    end
  end

  describe 'when nothing is missing' do
    it 'changes nothing with Force 2FA off' do
      template = create(:template, account:, author: user)

      sign_in_with_password
      expect_signed_in

      get '/api/templates'
      expect(response).to have_http_status(:ok)

      head ActiveStorage::Blob.proxy_path(template.documents_attachments.first.blob)
      expect(response).to have_http_status(:ok)
    end

    it 'changes nothing for a user with a code, also while viewing as the testing user' do
      force_2fa
      add_code

      sign_in_with_password(code: user.current_otp)
      expect_signed_in

      get '/api/templates'
      expect(response).to have_http_status(:ok)

      post testing_account_path
      force_2fa(account.testing_accounts.first)
      expect_signed_in
    end
  end

  describe 'the background jobs page' do
    before do
      require 'sidekiq/web'

      Rails.application.reload_routes!

      allow(Sidekiq::Web).to receive(:call).and_return([200, { 'content-type' => 'text/plain' }, ['jobs']])
    end

    it 'opens for an admin when nothing is missing' do
      sign_in_with_password

      get '/jobs'

      expect(response.body).to eq('jobs')
    end

    it 'does not exist for an admin who still has to set up 2FA' do
      force_2fa
      sign_in_with_password

      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
      expect(Sidekiq::Web).not_to have_received(:call)
    end
  end

  describe 'how long a sign-in lasts' do
    let!(:start) { Time.current }

    it 'ends 14 days after the password in a browser that keeps its session' do
      sign_in_with_password
      cookies.delete(remember_cookie)

      travel_to(start + 14.days - 1.minute)
      expect_signed_in

      travel_to(start + 14.days + 1.minute)
      expect_signed_out

      get '/api/templates'
      expect(response).to have_http_status(:unauthorized)
    end

    it 'does not start again when the browser comes back on the remember cookie' do
      sign_in_with_password

      travel_to(start + 10.days)
      close_browser
      expect_signed_in
      expect(cookies.get_cookie(remember_cookie).expires).to be_within(1.minute).of(start + 14.days)

      travel_to(start + 14.days - 1.minute)
      expect_signed_in
      close_browser
      expect_signed_in

      travel_to(start + 14.days + 1.minute)
      expect_signed_out
    end

    it 'refuses a remember cookie older than 14 days even if the browser still sends it' do
      sign_in_with_password
      value = User.serialize_into_cookie(user.reload)

      travel_to(start + 14.days - 1.minute)
      expect(User.serialize_from_cookie(*value)).to eq(user)

      travel_to(start + 14.days + 1.minute)
      expect(User.serialize_from_cookie(*value)).to be_nil
    end

    it 'starts a new period when the password is entered again' do
      sign_in_with_password

      travel_to(start + 15.days)
      expect_signed_out
      sign_in_with_password

      travel_to(start + 28.days)
      expect_signed_in
    end

    it 'keeps the start when the user changes the password while signed in' do
      sign_in_with_password

      travel_to(start + 10.days)
      patch update_password_settings_profile_index_path,
            params: { user: { password: 'another_password', password_confirmation: 'another_password',
                              current_password: password } }
      expect_signed_in

      travel_to(start + 14.days + 1.minute)
      expect_signed_out
    end

    it 'gives a sign-in from a password reset the same 14 days' do
      token = user.send(:set_reset_password_token)

      put user_password_path, params: { user: { reset_password_token: token, password: 'another_password',
                                                password_confirmation: 'another_password' } }

      travel_to(start + 13.days)
      expect_signed_in

      travel_to(start + 14.days + 1.minute)
      expect_signed_out
    end

    it 'gives the sign-in from the first setup the same 14 days' do
      post setup_index_path, params: {
        account: { name: 'Example', timezone: 'UTC', locale: 'en-US' },
        user: { first_name: 'John', last_name: 'Doe', email: 'john.doe@example.com', password: },
        encrypted_config: { value: 'http://localhost:3000' }
      }

      expect(response).to redirect_to(newsletter_path)

      travel_to(start + 13.days)
      expect_signed_in

      travel_to(start + 14.days + 1.minute)
      expect_signed_out
    ensure
      Docuseal.refresh_default_url_options!
    end

    it 'signs out a session that carries no start time, once' do
      allow(User).to receive(:serialize_into_session) { |record| [record.to_key, record.authenticatable_salt] }
      sign_in_with_password
      cookies.delete(remember_cookie)
      allow(User).to receive(:serialize_into_session).and_call_original

      expect_signed_out

      sign_in_with_password
      expect_signed_in
    end

    it 'does not read a remember cookie under the old name' do
      sign_in_with_password
      value = cookies[remember_cookie]
      close_browser
      cookies.delete(remember_cookie)
      cookies['remember_user_token'] = value

      expect_signed_out
    end

    it 'lets SESSION_REMEMBER_DAYS shorten the period' do
      stub_const('ENV', ENV.to_h.merge('SESSION_REMEMBER_DAYS' => '3'))

      sign_in_with_password

      travel_to(start + 3.days - 1.minute)
      expect_signed_in

      travel_to(start + 3.days + 1.minute)
      expect_signed_out
    end

    it 'never lets SESSION_REMEMBER_DAYS lengthen the period past 14 days' do
      [nil, '', '0', '-1', 'abc', '14', '15', '730'].each do |value|
        stub_const('ENV', ENV.to_h.merge('SESSION_REMEMBER_DAYS' => value))

        expect(SignInSession.max_age).to eq(14.days)
        expect(User.remember_for).to eq(14.days)
      end
    end
  end

  describe 'password length' do
    it 'needs 12 to 128 characters for a new or changed password' do
      expect(build(:user, password: 'a' * 11)).not_to be_valid
      expect(build(:user, password: 'a' * 12)).to be_valid
      expect(build(:user, password: 'a' * 128)).to be_valid
      expect(build(:user, password: 'a' * 129)).not_to be_valid

      expect(user.update(password: 'a' * 11)).to be(false)
      expect(user.update(password: 'a' * 12)).to be(true)
    end

    it 'keeps an existing shorter password working until it is changed' do
      user.password = 'short'
      user.save!(validate: false)

      sign_in_with_password(with: 'short')
      expect_signed_in

      patch update_contact_settings_profile_index_path, params: { user: { first_name: 'Joan' } }
      expect(user.reload.first_name).to eq('Joan')

      patch update_password_settings_profile_index_path,
            params: { user: { password: 'shorter', password_confirmation: 'shorter', current_password: 'short' } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(user.reload.valid_password?('short')).to be(true)
    end
  end
end
