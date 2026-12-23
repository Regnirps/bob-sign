# frozen_string_literal: true

# BOB Pro: Admin and Member roles: who sets them, the account's last active Admin, and what ends test mode.
describe 'User roles' do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }
  let(:second_admin) { create(:user, account:) }
  let(:member) { create(:user, :member, account:) }
  let(:last_admin_alert) { 'An account needs at least one active Admin, so nothing was changed.' }

  def change_user(user, **attrs)
    patch user_path(user), params: { user: attrs }
  end

  describe 'how a user gets a role' do
    it 'starts a user made any other way as a Member' do
      expect(User.new.role).to eq('member')
      expect(User::ROLES).to eq(%w[admin member])
    end

    it 'makes the first person an Admin' do
      post setup_index_path, params: { user: { first_name: 'First', last_name: 'Person', email: 'first@example.com',
                                               password: 'strong_password' },
                                       account: { name: 'New', timezone: 'UTC' },
                                       encrypted_config: { value: 'https://sign.example.com' } }

      expect(User.find_by!(email: 'first@example.com')).to be_active_admin
    end

    it 'makes the demo user an Admin' do
      account
      allow(Docuseal).to receive(:demo?).and_return(true)

      get root_path

      expect(User.find_by!(first_name: 'Demo')).to be_active_admin
    end

    it 'invites with the role chosen on the form, and a Member when it is missing or unknown' do
      sign_in(admin)

      get new_user_path
      expect(Nokogiri::HTML(response.body).css('select[name="user[role]"] option').pluck('value', 'selected'))
        .to eq([%w[member selected], ['admin', nil]])

      { 'admin' => 'admin', 'member' => 'member', nil => 'member', '' => 'member', 'owner' => 'member',
        'integration' => 'member' }.each_with_index do |(chosen, stored), index|
        email = "person#{index}@example.com"
        post users_path, params: { user: { first_name: 'New', email:, role: chosen }.compact }
        expect(User.find_by!(email:).role).to eq(stored), chosen.inspect
      end
    end

    it 'gives a re-invited person the role on the form, not the one they had' do
      sign_in(admin)
      old = create(:user, account:, archived_at: Time.current)

      post users_path, params: { user: { first_name: 'Back', email: old.email } }
      expect(old.reload).to have_attributes(role: 'member', archived_at: nil)

      old.update!(archived_at: Time.current)
      post users_path, params: { user: { first_name: 'Back', email: old.email, role: 'admin' } }
      expect(old.reload).to have_attributes(role: 'admin', archived_at: nil)
    end

    it 'lets an Admin change a role, and refuses one the app does not have' do
      sign_in(admin)

      change_user(member, role: 'admin')
      expect(member.reload.role).to eq('admin')
      change_user(member, role: 'member')
      expect(member.reload.role).to eq('member')

      ['owner', '', 'integration'].each do |role|
        change_user(member, role:, first_name: 'Changed')
        expect(member.reload).to have_attributes(role: 'member', first_name: member.first_name)
        expect(member.first_name).not_to eq('Changed')
      end
    end

    it 'keeps the stored role when someone is unarchived, and shows it in the archived list' do
      sign_in(admin)
      member.update!(archived_at: Time.current)

      get settings_archived_users_path
      expect(Nokogiri::HTML(response.body).css('tbody tr').text).to include(member.email).and include('Member')

      change_user(member, archived_at: '')
      expect(member.reload).to have_attributes(role: 'member', archived_at: nil)
    end

    it 'lets nobody change their own role or archive themselves' do
      second_admin
      sign_in(admin)

      change_user(admin, role: 'member')
      change_user(admin, archived_at: Time.current)
      delete user_path(admin)

      expect(admin.reload).to be_active_admin
    end
  end

  describe 'the last active Admin' do
    let(:other_account) { create(:account) }

    # Someone still signed in here who is no longer the account's Admin by the time the change is saved.
    def as_outgoing_admin
      sign_in(second_admin)
      allow_any_instance_of(UsersController).to receive(:current_user).and_return(second_admin)
      second_admin
      User.where(id: second_admin.id).update_all(role: 'member')
    end

    it 'cannot be demoted, archived or moved away' do
      admin
      as_outgoing_admin
      allow(Account).to receive(:accessible_by).and_return(Account.all)
      allow_any_instance_of(Ability).to receive(:authorize!).and_return(true)

      [
        -> { change_user(admin, role: 'member') },
        -> { change_user(admin, archived_at: Time.current) },
        -> { delete user_path(admin) },
        -> { change_user(admin, account_id: other_account.id) }
      ].each do |change|
        change.call
        expect(admin.reload).to have_attributes(role: 'admin', archived_at: nil, account_id: account.id)
        expect(flash[:alert]).to eq(last_admin_alert)
      end
    end

    it 'does not count archived, unknown, testing or other accounts’ users' do
      create(:user, account:, archived_at: Time.current)
      create(:user, account:, role: 'integration')
      create(:user, account: other_account)
      member
      admin
      Accounts.find_or_create_testing_user(account)

      admin.role = 'member'
      expect { Users::ChangeAccess.save(admin) }.to raise_error(Users::ChangeAccess::LastAdmin)
      expect(admin.reload.role).to eq('admin')
    end

    it 'can go once there is another one, and other changes are never held up' do
      sign_in(second_admin)
      admin

      change_user(admin, role: 'member')
      expect(admin.reload.role).to eq('member')
      change_user(admin, first_name: 'Renamed')
      expect(admin.reload.first_name).to eq('Renamed')
      delete user_path(admin)
      expect(admin.reload.archived_at).to be_present
      change_user(second_admin, first_name: 'Renamed')
      expect(second_admin.reload.first_name).to eq('Renamed')
    end
  end

  describe 'an old row that the app would no longer accept' do
    let(:old_row) { create(:user, account:).tap { |user| user.update_columns(email: "o'brien@example.com") } }

    before { sign_in(admin) }

    it 'can be removed and put back, and an edit of it says what is wrong' do
      expect(old_row).not_to be_valid

      delete user_path(old_row)
      expect(old_row.reload.archived_at).to be_present
      expect(flash[:notice]).to eq('User has been removed.')

      change_user(old_row, archived_at: '')
      expect(old_row.reload.archived_at).to be_nil

      change_user(old_row, archived_at: Time.current)
      expect(old_row.reload.archived_at).to be_present

      change_user(old_row, role: 'member')
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('Email is invalid')
      expect(old_row.reload.role).to eq('admin')
    end

    it 'is still refused as the last active Admin' do
      other = create(:account)
      old_row.update_columns(account_id: other.id)
      old_row.reload.archived_at = Time.current

      expect { Users::ChangeAccess.save(old_row) }.to raise_error(Users::ChangeAccess::LastAdmin)
      expect(old_row.reload.archived_at).to be_nil
    end

    it 'does not hold up removing an Admin when it is the testing user' do
      Accounts.find_or_create_testing_user(account)
      testing_user = User.find_by!(account: account.testing_accounts)
      testing_user.update_columns(email: "o'brien+test@example.com")

      expect { delete user_path(second_admin) }.to(change { testing_user.reload.encrypted_password })
      expect(second_admin.reload.archived_at).to be_present
    end

    it 'does not say that someone was removed when they were not' do
      allow(Users::ChangeAccess).to receive(:save).and_return(false)

      delete user_path(second_admin)

      expect(flash[:notice]).to be_nil
      expect(flash[:alert]).to eq('Unable to remove user.')
    end
  end

  describe 'test mode' do
    let(:testing_user) { User.find_by!(account: account.testing_accounts) }

    def start_test_mode
      second_admin
      sign_in(admin)
      post testing_account_path
      get settings_profile_index_path
      expect(response.body).to include(CGI.escapeHTML(testing_user.email))
    end

    def api_user_id(**headers)
      get('/api/user', headers:)
      response.parsed_body['id']
    end

    it 'makes the testing user an Admin of the testing account only' do
      start_test_mode

      expect(testing_user).to be_active_admin
      expect(testing_user.account).to be_testing
      expect(User.active_admins.where(account:)).to contain_exactly(admin, second_admin)
    end

    it 'runs an API request from the browser as the real person, never as the testing user' do
      start_test_mode

      expect(api_user_id).to eq(admin.id)
      expect(api_user_id('x-auth-token': testing_user.access_token.token)).to eq(admin.id)

      reset!
      expect(api_user_id('x-auth-token': testing_user.access_token.token)).to eq(testing_user.id)
    end

    {
      'demoted' => ->(user, _) { user.role = 'member' },
      'archived' => ->(user, _) { user.archived_at = Time.current },
      'moved to another account' => ->(user, other) { user.account = other }
    }.each do |name, change|
      it "ends when the Admin is #{name}, and the testing user's tokens and password are replaced" do
        start_test_mode
        old_token = testing_user.access_token.token
        old_mcp_token = testing_user.mcp_tokens.create!(name: 'Test').token
        old_password = testing_user.encrypted_password

        person = User.find(admin.id)
        change.call(person, create(:account))
        Users::ChangeAccess.save(person)

        get settings_profile_index_path
        expect(response.body).not_to include(CGI.escapeHTML(testing_user.email))
        expect(name == 'archived' ? response.location : session[:impersonated_user_id])
          .to eq(name == 'archived' ? new_user_session_url : nil)

        reset!

        get '/api/user', headers: { 'x-auth-token': old_token }
        expect(response).to have_http_status(:unauthorized)

        post '/mcp', params: { jsonrpc: '2.0', id: 1, method: 'ping' }.to_json,
                     headers: { Authorization: "Bearer #{old_mcp_token}", 'Content-Type': 'application/json' }
        expect(response).to have_http_status(:unauthorized)

        reloaded = User.find(testing_user.id)
        expect(reloaded.encrypted_password).not_to eq(old_password)
        expect(reloaded.access_token.token).not_to eq(old_token)
      end
    end

    it 'goes on for an Admin when only their name changes' do
      start_test_mode
      token = testing_user.access_token.token

      person = User.find(admin.id)
      person.first_name = 'Renamed'
      Users::ChangeAccess.save(person)

      get settings_profile_index_path
      expect(response.body).to include(CGI.escapeHTML(testing_user.email))
      expect(User.find(testing_user.id).access_token.token).to eq(token)
    end
  end

  it 'applies a role change on the next request, in an open session and for a token' do
    submission = create(:submission, :with_submitters, template: create(:template, account:, author: second_admin),
                                                       created_by_user: second_admin)
    headers = { 'x-auth-token': admin.access_token.token }
    sign_in(admin)

    get submission_path(submission)
    expect(response).to have_http_status(:ok)

    User.find(admin.id).update!(role: 'member')

    get submission_path(submission)
    expect(response).to redirect_to(root_path)

    reset!
    get("/api/submissions/#{submission.id}", headers:)
    expect(response).to have_http_status(:forbidden)

    User.find(admin.id).update!(role: 'admin')
    get("/api/submissions/#{submission.id}", headers:)
    expect(response).to have_http_status(:ok)
  end

  it 'takes back access to a template on the next request once it is no longer shared' do
    template = create(:template, account:, author: admin, shared_with_team: true)
    sign_in(member)

    get template_path(template)
    expect(response).to have_http_status(:ok)

    template.update!(shared_with_team: false)

    get template_path(template)
    expect(response).to redirect_to(root_path)
  end
end
