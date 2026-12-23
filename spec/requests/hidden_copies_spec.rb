# frozen_string_literal: true

# BOB Pro: who gets a hidden copy of the signed documents, decided when the emails go out.
describe 'Hidden copies' do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }
  let(:member) { create(:user, :member, account:, email: 'member@example.com') }
  let(:other_member) { create(:user, :member, account:) }
  let(:typed) { 'typed@example.com' }

  before do
    create(:encrypted_config, account:, key: EncryptedConfig::ESIGN_CERTS_KEY,
                              value: GenerateCertificate.call.transform_values(&:to_pem))
    allow(Accounts).to receive(:can_send_emails?).and_return(true)
  end

  def template_of(author, bcc: nil, **)
    create(:template, account:, author:, only_field_types: %w[text],
                      preferences: { bcc_completed: bcc }.compact, **)
  end

  def account_address(value)
    create(:account_config, account:, key: AccountConfig::BCC_EMAILS, value:)
  end

  # Sends from the page, with or without "Add BCC", and signs. Returns everyone who gets the signed documents as a
  # notice or a hidden copy, without the signer.
  def recipients(template, sender, bcc: nil)
    sign_in(sender)
    params = { emails: 'signer@example.com' }
    params[:bcc_completed] = [bcc] if bcc
    post(template_submissions_path(template), params:)

    copies_for(Submission.order(:id).last)
  end

  def copies_for(submission)
    submitter = submission.submitters.first
    submitter.update!(completed_at: Time.current)
    submission.template_schema ||= submission.template.schema
    submission.template_fields ||= submission.template.fields
    submission.update!(completed_at: Time.current)
    ActionMailer::Base.deliveries.clear

    Sidekiq.testing!(:inline) { ProcessSubmitterCompletionJob.new.perform('submitter_id' => submitter.id) }

    ActionMailer::Base.deliveries.flat_map { |mail| mail.to.to_a + mail.bcc.to_a } - ['signer@example.com']
  end

  [nil, 'typed@example.com'].each do |bcc|
    describe(bcc ? 'when the sender types an address' : 'when the sender types no address') do
      let(:extra) { [bcc].compact }

      it "skips a Member's address on an Admin's template" do
        expect(recipients(template_of(admin, bcc: 'MEMBER@example.com'.tap { member }), admin, bcc:))
          .to contain_exactly(admin.email, *extra)
      end

      it "skips every address of a Member's unshared template when an Admin sends from it" do
        template = template_of(other_member, bcc: "member@example.com, outside@example.org, #{other_member.email}")
        member

        expect(recipients(template, admin, bcc:)).to contain_exactly(admin.email, *extra)
      end

      it "uses a shared template's address, but not one of a Member who did not send it" do
        template = template_of(admin, bcc: "#{member.email}, outside@example.org", shared_with_team: true)

        expect(recipients(template, other_member, bcc:))
          .to contain_exactly(other_member.email, 'outside@example.org', *extra)
      end

      it 'uses none of the original on a clone' do
        template = template_of(admin, bcc: "#{member.email}, outside@example.org", shared_with_team: true)
        sign_in(other_member)
        post template_clone_index_path(template), params: { template: { name: 'Copy' } }
        copy = other_member.templates.find_by!(name: 'Copy')

        expect(copy.preferences).not_to have_key('bcc_completed')
        expect(recipients(copy, other_member, bcc:)).to contain_exactly(other_member.email, *extra)
      end

      it "skips a Member's address in the account's setting and uses the others" do
        account_address("#{member.email}, archive@example.org")

        expect(recipients(template_of(admin), admin, bcc:))
          .to contain_exactly(admin.email, 'archive@example.org', *extra)
      end

      it 'skips an archived Admin and uses an active one' do
        gone = create(:user, account:, archived_at: Time.current)
        active = create(:user, account:)
        account_address("#{gone.email}, #{active.email}")

        expect(recipients(template_of(admin), admin, bcc:)).to contain_exactly(admin.email, active.email, *extra)
      end

      it "uses the account's address when all of the template's are skipped, and not when one is used" do
        account_address('archive@example.org')

        expect(recipients(template_of(admin, bcc: member.email), admin, bcc:))
          .to contain_exactly(admin.email, 'archive@example.org', *extra)
        expect(recipients(template_of(admin, bcc: 'outside@example.org'), admin, bcc:))
          .to contain_exactly(admin.email, 'outside@example.org', *extra)
      end

      it 'sends a sender one copy, not two, when the address is their own' do
        account_address(member.email.upcase)

        expect(recipients(template_of(member), member, bcc:)).to contain_exactly(member.email, *extra)
      end
    end
  end

  it 'uses the typed and the stored address for a template with several signers too' do
    account_address("#{member.email}, archive@example.org")
    template = template_of(admin, submitter_count: 2)
    signers = template.submitters.map.with_index { |s, i| { uuid: s['uuid'], email: "signer#{i}@example.com" } }

    sign_in(admin)
    post template_submissions_path(template),
         params: { submission: { '1' => { submitters: signers } }, bcc_completed: [typed] }

    submission = Submission.order(:id).last
    submission.submitters.each { |submitter| submitter.update!(completed_at: Time.current) }

    expect(HiddenCopies.for_submission(submission)).to contain_exactly(typed, 'archive@example.org')
  end

  it 'shows no stored address on the send form' do
    account_address('archive@example.org')

    [template_of(admin, shared_with_team: true),
     template_of(admin, bcc: 'outside@example.org', shared_with_team: true)].each do |template|
      [admin, member].each do |sender|
        sign_in(sender)
        get new_template_submission_path(template)
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include('archive@example.org')
        expect(response.body).not_to include('outside@example.org')
      end
    end
  end

  it 'lets an address in an API request replace the default, as before' do
    account_address('archive@example.org')
    template = template_of(admin)

    { typed => [admin.email, typed], nil => [admin.email, 'archive@example.org'] }.each do |bcc, expected|
      post '/api/submissions', headers: { 'x-auth-token': admin.access_token.token }, as: :json,
                               params: { template_id: template.id, submitters: [{ email: 'signer@example.com' }],
                                         bcc_completed: bcc }.compact
      expect(response).to have_http_status(:ok)
      expect(copies_for(Submission.order(:id).last)).to match_array(expected)
    end
  end

  it "does not carry a Member's typed address to a document an Admin signs again" do
    account_address('archive@example.org')
    template = template_of(admin, shared_with_team: true)
    sign_in(member)
    post template_submissions_path(template),
         params: { emails: admin.email, bcc_completed: [member.email] }
    original = Submission.order(:id).last
    original.submitters.first.update!(completed_at: Time.current)
    original.update!(completed_at: Time.current, template_fields: template.fields, template_schema: template.schema)

    sign_in(admin)
    put submitters_resubmit_path(original.submitters.first)

    again = Submission.order(:id).last
    expect(again).to have_attributes(created_by_user_id: admin.id)
    expect(again).not_to eq(original)
    expect(again.preferences).not_to have_key('bcc_completed')
    expect(copies_for(again)).to include('archive@example.org')
    expect(copies_for(again)).not_to include(member.email)
  end

  it 'still sends hidden copies of a document nobody is recorded as having sent, and no sender notice' do
    account_address("#{member.email}, archive@example.org")
    submission = create(:submission, :with_submitters, template: template_of(member), created_by_user: nil,
                                                       source: :self)

    copies = copies_for(submission)

    expect(copies).to include('archive@example.org')
    expect(copies).not_to include(member.email)

    ActionMailer::Base.deliveries.each do |mail|
      expect(mail[:from].value).to include(account.name)
      expect(mail.reply_to).to be_blank
    end
  end

  describe 'setting an address' do
    it 'is for Admins only, on the page' do
      template = template_of(member, bcc: 'outside@example.org')

      sign_in(member)
      get template_preferences_path(template)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('outside@example.org')

      expect do
        post template_preferences_path(template), params: { template: { preferences: { bcc_completed: typed } } }
        put template_path(template), params: { template: { preferences: { bcc_completed: typed } } }, as: :json
        put "/api/templates/#{template.id}", params: { template: { preferences: { bcc_completed: typed } } }, as: :json
      end.not_to(change { template.reload.preferences['bcc_completed'] })

      get "/api/templates/#{template.id}"
      expect(response.body).not_to include('outside@example.org')
      get edit_template_path(template)
      expect(response.body).not_to include('outside@example.org')

      # Their own settings still save, and leave the address as it is.
      post template_preferences_path(template), params: { template: { preferences: { submitters_order: 'random' } } }
      expect(template.reload.preferences).to include('submitters_order' => 'random',
                                                     'bcc_completed' => 'outside@example.org')

      sign_in(admin)
      post template_preferences_path(template), params: { template: { preferences: { bcc_completed: typed } } }
      expect(template.reload.preferences['bcc_completed']).to eq(typed)
    end
  end

  describe "changing someone's login email" do
    let!(:template) { template_of(admin, bcc: 'old@example.com, outside@example.org', name: 'Uses The Old One') }
    let(:person) { create(:user, account:, email: 'old@example.com') }

    before do
      account_address('OLD@example.com')
      sign_in(admin)
    end

    it 'shows the Admin every hidden-copy address that is still the old one, to keep or clear' do
      patch user_path(person), params: { user: { email: 'new@example.com' } }
      expect(response).to redirect_to(settings_hidden_copies_path(email: 'old@example.com'))

      get settings_hidden_copies_path(email: 'old@example.com')
      expect(response.body).to include('Uses The Old One', 'The account&#39;s notification settings')

      delete settings_hidden_copies_path, params: { email: 'old@example.com' }
      expect(template.reload.preferences['bcc_completed']).to eq('outside@example.org')
      expect(account.account_configs).not_to exist(key: AccountConfig::BCC_EMAILS)
    end

    it 'keeps what someone saved on the template while the old address was being cleared' do
      allow(HiddenCopies).to receive(:using).and_wrap_original do |original, *args|
        original.call(*args).tap do
          Template.find(template.id).update!(
            preferences: { bcc_completed: 'old@example.com, added@example.org', submitters_order: 'random' }
          )
        end
      end

      delete settings_hidden_copies_path, params: { email: 'old@example.com' }

      expect(template.reload.preferences).to eq('bcc_completed' => 'added@example.org', 'submitters_order' => 'random')
    end

    it 'shows nothing when only the name changes or the old address is not used' do
      patch user_path(person), params: { user: { first_name: 'Renamed', email: person.email } }
      expect(response).to redirect_to(settings_users_path)

      patch user_path(member), params: { user: { email: 'other@example.com' } }
      expect(member.reload.email).to eq('other@example.com')
      expect(response).to redirect_to(settings_users_path)
    end

    it 'does the same when an Admin changes their own' do
      admin.update!(email: 'outside@example.org')
      patch update_contact_settings_profile_index_path, params: { user: { email: 'admin-new@example.com' } }

      expect(response).to redirect_to(settings_hidden_copies_path(email: 'outside@example.org'))
    end
  end

  # The Admin's change lands after the Member's request has loaded the template and before it saves.
  describe 'sharing that lands while its author saves' do
    let(:template) { template_of(member) }

    before do
      template.update!(preferences: { request_email_subject: 'Old' })
      sign_in(member)

      shared = false
      allow_any_instance_of(Ability).to receive(:authorize!).and_wrap_original do |original, *args|
        original.call(*args).tap do
          Template.where(id: template.id).update_all(shared_with_team: true) unless shared
          shared = true
        end
      end
    end

    it 'refuses to save its preferences' do
      post template_preferences_path(template), params: { template: { preferences: { request_email_subject: 'New' } } }

      expect(response).to redirect_to(root_path)
      expect(template.reload).to have_attributes(shared_with_team: true,
                                                 preferences: { 'request_email_subject' => 'Old' })
    end

    it 'refuses to reset its preferences' do
      delete template_preferences_path(template), params: { config_key: AccountConfig::SUBMITTER_INVITATION_EMAIL_KEY }

      expect(response).to redirect_to(root_path)
      expect(template.reload).to have_attributes(shared_with_team: true,
                                                 preferences: { 'request_email_subject' => 'Old' })
    end

    it 'sends without saving the message to the template' do
      post template_submissions_path(template),
           params: { emails: 'signer@example.com', save_message: '1', is_custom_message: '1', subject: 'New',
                     body: 'New {{submitter.link}}' }

      expect(Submission.last).to have_attributes(template_id: template.id, created_by_user_id: member.id)
      expect(template.reload).to have_attributes(shared_with_team: true,
                                                 preferences: { 'request_email_subject' => 'Old' })
    end
  end

  it 'saves the message to the template when asked to' do
    template = template_of(member)
    sign_in(member)

    post template_submissions_path(template),
         params: { emails: 'signer@example.com', save_message: '1', is_custom_message: '1', subject: 'New' }

    expect(template.reload.preferences).to include('request_email_subject' => 'New')
  end

  describe 'sharing a template with the team' do
    def share(template, **params)
      put template_team_sharing_path(template), params: { shared_with_team: true, **params }
    end

    before { sign_in(admin) }

    it 'is switched on and off by an Admin, and only an Admin sees it' do
      template = template_of(member)

      get template_preferences_path(template)
      expect(response.body).to include('Shared with the team')

      share(template)
      expect(template.reload).to be_shared_with_team

      sign_in(member)
      get template_path(template)
      expect(response).to have_http_status(:ok)
      get edit_template_path(template)
      expect(response).to redirect_to(root_path)

      sign_in(admin)
      delete template_path(template)
      expect(template.reload).to have_attributes(shared_with_team: true, archived_at: be_present)
      put template_team_sharing_path(template), params: { shared_with_team: false }
      expect(template.reload).not_to be_shared_with_team

      template.update!(archived_at: nil)
      sign_in(member)
      get edit_template_path(template)
      expect(response).to have_http_status(:ok)
      get template_preferences_path(template)
      expect(response.body).not_to include('Shared with the team')
      share(template)
      expect(template.reload).not_to be_shared_with_team
    end

    it 'asks what to do with a hidden-copy address before anything is shared' do
      template = template_of(admin, bcc: 'outside@example.org')

      share(template)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('outside@example.org', 'Keep and share', 'Clear and share')
      expect(template.reload).not_to be_shared_with_team

      share(template, hidden_copy: 'keep', addresses: 'outside@example.org')
      expect(template.reload).to have_attributes(shared_with_team: true,
                                                 preferences: include('bcc_completed' => 'outside@example.org'))
    end

    it 'clears the address when asked to, and always one of a person who is not an Admin' do
      template = template_of(admin, bcc: 'outside@example.org')
      share(template, hidden_copy: 'clear', addresses: 'outside@example.org')
      expect(template.reload).to be_shared_with_team
      expect(template.preferences).not_to have_key('bcc_completed')

      template = template_of(admin, bcc: "#{member.email}, outside@example.org")
      share(template, hidden_copy: 'keep', addresses: "#{member.email}, outside@example.org")
      expect(template.reload.preferences['bcc_completed']).to eq('outside@example.org')
    end

    it 'asks again when the address changed after the Admin was shown it' do
      template = template_of(admin, bcc: 'changed@example.org')

      share(template, hidden_copy: 'keep', addresses: 'outside@example.org')

      expect(response).to have_http_status(:unprocessable_content)
      expect(template.reload).not_to be_shared_with_team
    end
  end
end
