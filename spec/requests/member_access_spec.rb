# frozen_string_literal: true

# BOB Pro: what a person with a Member login reaches, by every route, of their own and of someone else's.
describe 'Member access' do
  let(:account) { create(:account) }
  let!(:admin) { create(:user, account:, first_name: 'Hidden', last_name: 'Colleague', email: 'colleague@example.com') }
  let(:member) { create(:user, :member, account:, first_name: 'Mary', last_name: 'Member') }

  let(:hidden_folder) { create(:template_folder, account:, author: admin, name: 'Hidden Folder') }
  let(:other_template) { build_template('Hidden Template', author: admin, folder: hidden_folder) }
  let(:other_submission) { build_submission(other_template, admin, 'hidden-signer') }
  let(:own_template) { build_template('Own Template', author: member) }
  let(:own_submission) { build_submission(own_template, member, 'own-signer') }

  let(:hidden_words) { /Hidden|colleague@example|hidden-signer/ }

  before do
    other_submission
    own_submission
  end

  def build_template(name, author:, **attrs)
    create(:template, account:, author:, name:, only_field_types: %w[text], **attrs)
  end

  def build_submission(template, sender, signer, **attrs)
    submission = create(:submission, template:, created_by_user: sender, **attrs)

    create(:submitter, submission:, uuid: template.submitters.first['uuid'], name: signer,
                       email: "#{signer}@example.com", completed_at: 1.day.ago)
    submission.update!(completed_at: 1.day.ago)

    [template, submission].each { |record| SearchEntries.reindex_record(record) }
    submission.submitters.each { |submitter| SearchEntries.reindex_record(submitter) }

    submission
  end

  def expect_refused
    expect(response.status).to be_in([302, 303, 403, 404])
    expect(response).to redirect_to(root_path) if response.redirect?
    expect(response.body).not_to match(hidden_words)
  end

  def api(method, path, user: member, **)
    public_send(method, path, headers: { 'x-auth-token': user.access_token.token }, as: :json, **)
  end

  def expired_file_path(blob)
    ActiveStorage::Blob.proxy_path(blob, expires_at: 1.hour.ago)
  end

  describe 'pages' do
    before { sign_in(member) }

    it "refuses every page of someone else's submission" do
      submission = other_submission
      submitter = submission.submitters.first

      [
        submission_path(submission), tab_submission_path(submission, tab: 'recipients'),
        submission_events_path(submission), submission_download_index_path(submission),
        submission_download_index_path(submission, combined: true), submission_documents_metadata_path(submission),
        edit_submitter_path(submitter), submitter_download_index_path(submitter)
      ].each do |path|
        get path
        expect_refused
      end
    end

    it "refuses every change to someone else's submission" do
      submission = other_submission
      submitter = submission.submitters.first
      saved = -> { [submission.reload.attributes, submitter.reload.attributes, Submission.count] }

      expect do
        delete submission_path(submission)
        expect_refused
        delete submission_path(submission, permanently: true)
        expect_refused
        post submission_unarchive_index_path(submission)
        expect_refused
        patch submitter_path(submitter), params: { submitter: { email: 'new@example.com' } }
        expect_refused
        post submitter_send_email_index_path(submitter)
        expect_refused
        put submitters_resubmit_path(submitter)
        expect_refused
      end.not_to(change(&saved))

      expect(SendSubmitterInvitationEmailJob.jobs).to be_empty
    end

    it "refuses every page of someone else's template" do
      template = other_template

      [
        template_path(template), edit_template_path(template), new_template_clone_path(template),
        template_documents_path(template), template_documents_page_objects_path(template),
        template_documents_metadata_path(template), template_documents_crop_index_path(template),
        template_archived_index_path(template), new_template_submission_path(template),
        edit_template_folder_path(template), template_preview_path(template), template_form_path(template),
        template_code_modal_path(template), template_preferences_path(template), template_versions_path(template),
        template_share_link_path(template), template_share_link_qr_path(template),
        new_template_submissions_export_path(template), template_submissions_export_index_path(template, format: :csv),
        template_submissions_export_index_path(template, format: :xlsx), template_path(template, q: 'hidden')
      ].each do |path|
        get path
        expect_refused
      end
    end

    it "refuses every change to someone else's template" do
      template = other_template
      saved = -> { [template.reload.attributes, Template.count, Submission.count, TemplateFolder.count] }

      expect do
        [
          [:delete, template_path(template), {}],
          [:delete, template_path(template, permanently: true), {}],
          [:patch, template_path(template), { template: { name: 'Taken' } }],
          [:post, template_clone_index_path(template), { template: { name: 'Taken' } }],
          [:post, template_clone_and_replace_index_path(template), {}],
          [:post, template_documents_path(template), {}],
          [:post, template_documents_modify_index_path(template), {}],
          [:post, template_documents_crop_index_path(template), {}],
          [:post, template_detect_fields_path(template), {}],
          [:post, template_restore_index_path(template), {}],
          [:post, template_submissions_path(template), { emails: 'new@example.com' }],
          [:put, template_folder_path(template), { name: 'Taken' }],
          [:post, template_preferences_path(template),
           { template: { preferences: { bcc_completed: 'a@example.com' } } }],
          [:post, template_versions_path(template), {}],
          [:post, template_share_link_path(template), { template: { shared_link: true } }],
          [:put, template_team_sharing_path(template), { shared_with_team: true }],
          [:post, template_recipients_path(template), { template: { submitters: {} } }],
          [:post, template_prefillable_fields_path(template), {}],
          [:put, start_form_self_path(template), {}]
        ].each do |method, path, params|
          public_send(method, path, params:)
          expect(response).to have_http_status(:forbidden).or redirect_to(root_path)
          expect(response.body).not_to match(hidden_words)
        end
      end.not_to(change(&saved))
    end

    it "keeps someone else's names out of every list, search, filter and count" do
      other_submission.update!(archived_at: Time.current)
      archived = build_template('Hidden Archived', author: admin, archived_at: Time.current)
      build_submission(archived, admin, 'hidden-signer-two')

      [
        root_path, templates_path, submissions_path, templates_archived_index_path, submissions_archived_index_path,
        templates_shared_index_path,
        search_index_path(q: 'hidden'), search_index_path(q: 'hidden', scope: 'folders'),
        search_index_path(q: 'hidden', scope: 'submissions'), search_index_path(q: 'hidden', archived: true),
        submitters_autocomplete_index_path(q: 'hidden', field: 'email'),
        submitters_autocomplete_index_path(q: 'hidden'),
        template_folders_autocomplete_index_path, submissions_filter_path('author'), submissions_filter_path('folder'),
        settings_api_index_path, folder_path(own_template.folder), template_path(own_template),
        submission_path(own_submission), new_template_submission_path(own_template),
        edit_template_folder_path(own_template), settings_profile_index_path, new_template_path
      ].each do |path|
        get path

        expect(response).to have_http_status(:ok), path
        expect(response.body).not_to match(hidden_words), path
      end

      # A filter shows back what was asked for, and nothing about it.
      get submissions_path(author: admin.email)
      expect(response.body).not_to match(/Hidden|hidden-signer/)
      get submissions_path(folder: 'Hidden Folder')
      expect(response.body).not_to match(/Hidden (Template|Colleague)|colleague@example|hidden-signer/)
    end

    it 'does not say that archived documents exist when none are their own' do
      other_submission.update!(archived_at: Time.current)
      other_template.update!(archived_at: Time.current)

      get root_path
      expect(response.body).not_to include(templates_archived_index_path)

      get submissions_path
      expect(response.body).not_to include(submissions_archived_index_path)

      own_submission.update!(archived_at: Time.current)

      get submissions_path
      expect(response.body).to include(submissions_archived_index_path)
    end

    it 'searches only their own, in both search modes' do
      [true, false].each do |fulltext|
        allow(Docuseal).to receive(:fulltext_search?).and_return(fulltext)

        get search_index_path(q: 'hidden-signer', scope: 'submissions')
        expect(response.body).not_to include('hidden-signer@example.com')

        get search_index_path(q: 'own-signer', scope: 'submissions')
        expect(response.body).to include('own-signer')

        get submitters_autocomplete_index_path(q: 'hidden', field: 'email')
        expect(response.parsed_body).to eq([])

        get submitters_autocomplete_index_path(q: 'own', field: 'email')
        expect(response.parsed_body.pluck('email')).to eq(['own-signer@example.com'])
      end
    end

    it "shows no folder that holds only someone else's templates, and renames none" do
      get folder_path(hidden_folder)
      expect_refused

      own_folder = own_template.folder

      [hidden_folder, own_folder].each do |folder|
        get edit_folder_path(folder)
        expect_refused

        expect { patch folder_path(folder), params: { template_folder: { name: 'Taken' } } }
          .not_to(change { folder.reload.name })
        expect(response).to redirect_to(root_path)
      end
    end

    it 'opens and changes their own' do
      [
        submission_path(own_submission), submission_events_path(own_submission), template_path(own_template),
        edit_template_path(own_template), template_preferences_path(own_template),
        template_submissions_export_index_path(own_template, format: :csv), submissions_path
      ].each do |path|
        get path
        expect(response).to have_http_status(:ok), path
      end

      delete submission_path(own_submission)
      expect(own_submission.reload.archived_at).to be_present
      post submission_unarchive_index_path(own_submission)
      expect(own_submission.reload.archived_at).to be_nil

      delete template_path(own_template)
      expect(own_template.reload.archived_at).to be_present
      post template_restore_index_path(own_template)
      expect(own_template.reload.archived_at).to be_nil

      pending = build_submission(own_template, member, 'own-pending')
      pending.submitters.update_all(completed_at: nil)
      pending.update!(completed_at: nil)
      patch submitter_path(pending.submitters.first),
            params: { submitter: { email: 'changed@example.com' }, send_email: '1' }
      expect(pending.submitters.first.reload.email).to eq('changed@example.com')
      expect(SendSubmitterInvitationEmailJob.jobs.size).to eq(1)

      put template_folder_path(own_template), params: { name: 'My Folder' }
      expect(own_template.reload.folder.name).to eq('My Folder')
    end

    it 'deletes nothing for good, not even their own' do
      expect do
        delete submission_path(own_submission, permanently: true)
        expect_refused
        delete template_path(own_template, permanently: true)
        expect_refused
      end.not_to(change { [Submission.count, Template.count, own_submission.reload.archived_at] })

      [submission_path(own_submission), template_path(own_template), submissions_path, root_path].each do |path|
        get path
        expect(response.body).not_to include('permanently')
      end
    end

    it 'sends and uploads under their own name' do
      post template_submissions_path(own_template), params: { emails: 'new@example.com' }
      expect(Submission.last).to have_attributes(created_by_user_id: member.id, template_id: own_template.id)

      file = Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/sample-document.pdf'), 'application/pdf')
      post templates_upload_path, params: { files: [file] }
      expect(Template.last).to have_attributes(author_id: member.id, shared_with_team: false)
      expect(response).to redirect_to(edit_template_path(Template.last))
    end

    it 'answers a refused background save with an error, not a redirect' do
      own_template.update!(shared_with_team: true)

      put template_path(own_template), params: { template: { name: 'Taken' } }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(own_template.reload.name).to eq('Own Template')
    end

    it 'closes the signed-out way in to an unfinished document of someone else' do
      other_submission.submitters.update_all(completed_at: nil)
      other_submission.update!(completed_at: nil)

      expect { get submissions_preview_path(other_submission.slug) }.to raise_error(ActionController::RoutingError)
    end
  end

  describe 'settings' do
    before { sign_in(member) }

    it "closes the account's settings and other people" do
      webhook = create(:webhook_url, account:)

      [
        settings_users_path, settings_archived_users_path, settings_integration_users_path,
        settings_users_path(format: :csv),
        new_user_path, edit_user_path(admin), edit_user_path(member), settings_account_path,
        settings_notifications_path, settings_personalization_path, settings_email_index_path,
        settings_storage_index_path, settings_esign_path, new_settings_esign_path, settings_sso_index_path,
        settings_sms_path, settings_webhooks_path, settings_webhook_path(webhook), new_settings_webhook_path,
        settings_hidden_copies_path(email: 'a@example.com'), webhook_secret_path(webhook), webhook_hmac_path(webhook),
        testing_api_settings_path
      ].each do |path|
        get path
        expect(response).to redirect_to(root_path), path
        expect(response.body).not_to match(hidden_words)
      end

      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
    end

    it "changes none of the account's settings or people" do
      webhook = create(:webhook_url, account:)
      state = lambda {
        [account.reload.attributes, AccountConfig.count, EncryptedConfig.count,
         WebhookUrl.pluck(:url, :events, :secret),
         User.order(:id).pluck(:email, :role, :archived_at, :reset_password_token), Account.count]
      }

      expect do
        [
          [:post, users_path, { user: { email: 'new@example.com', role: 'admin' } }],
          [:patch, user_path(admin), { user: { role: 'member' } }],
          [:patch, user_path(member), { user: { role: 'admin' } }],
          [:delete, user_path(admin), {}],
          [:put, user_send_reset_password_path(admin), {}],
          [:patch, settings_account_path, { account: { name: 'Taken' } }],
          [:delete, settings_account_path, {}],
          [:post, account_configs_path, { account_config: { key: AccountConfig::FORCE_MFA, value: '1' } }],
          [:post, account_custom_fields_path, { value: [{ name: 'Taken' }] }],
          [:post, settings_notifications_path, { account_config: { key: AccountConfig::BCC_EMAILS, value: 'a@b.co' } }],
          [:post, settings_personalization_path,
           { account_config: { key: AccountConfig::FORM_COMPLETED_MESSAGE_KEY } }],
          [:post, settings_email_index_path, { encrypted_config: { value: { host: 'example.com' } } }],
          [:post, settings_storage_index_path, { encrypted_config: { value: { service: 'disk' } } }],
          [:post, settings_esign_path, {}],
          [:post, timestamp_server_index_path, { encrypted_config: { value: 'https://example.com' } }],
          [:post, settings_webhooks_path, { webhook_url: { url: 'https://example.com/a' } }],
          [:patch, settings_webhook_path(webhook), { webhook_url: { url: 'https://example.com/a' } }],
          [:delete, settings_webhook_path(webhook), {}],
          [:post, settings_webhook_resend_path(webhook), {}],
          [:patch, webhook_preference_path(webhook), { webhook_url: { events: { 'form.viewed' => '1' } } }],
          [:patch, webhook_secret_path(webhook), { webhook_url: { secret: { key: 'a', value: 'b' } } }],
          [:post, submission_resend_email_index_path(own_submission), {}],
          [:post, testing_account_path, {}],
          [:post, template_sharings_testing_index_path, { template_id: own_template.id, value: '1' }],
          [:post, settings_search_entries_reindex_index_path, {}],
          [:delete, settings_hidden_copies_path, { email: 'a@example.com' }]
        ].each do |method, path, params|
          public_send(method, path, params:)
          expect(response).to redirect_to(root_path), "#{method} #{path} gave #{response.status}"
        end
      end.not_to(change(&state))
    end

    it 'keeps their own profile, signature and tokens open' do
      create(:account_config, account:, key: AccountConfig::ENABLE_MCP_KEY, value: true)

      [settings_profile_index_path, settings_api_index_path, settings_mcp_index_path, edit_user_signature_path,
       edit_user_initials_path, settings_reveal_access_token_path, new_mfa_setup_path].each do |path|
        get path
        expect(response).to have_http_status(:ok), path
      end

      patch update_contact_settings_profile_index_path, params: { user: { first_name: 'Maria', email: member.email } }
      expect(member.reload.first_name).to eq('Maria')

      patch update_password_settings_profile_index_path,
            params: { user: { password: 'another_strong_password', password_confirmation: 'another_strong_password',
                              current_password: 'strong_password' } }
      expect(member.reload).to be_valid_password('another_strong_password')

      expect { post settings_mcp_index_path, params: { mcp_token: { name: 'Mine' } } }
        .to change { member.mcp_tokens.count }.by(1)

      get settings_profile_index_path
      expect(response.body).to include(settings_mcp_index_path)
      expect(response.body).not_to include(settings_users_path, settings_account_path, settings_notifications_path)
    end

    it "does not reach someone else's tokens" do
      create(:account_config, account:, key: AccountConfig::ENABLE_MCP_KEY, value: true)
      token = admin.mcp_tokens.create!(name: 'Hidden token')

      get settings_mcp_index_path
      expect(response.body).not_to include('Hidden token')

      delete settings_mcp_path(token)
      expect(response).to redirect_to(root_path)
      expect(token.reload.archived_at).to be_nil
    end

    it 'does not let them change their own login email' do
      expect do
        patch update_contact_settings_profile_index_path,
              params: { user: { first_name: 'Maria', email: 'hidden-signer@example.com' } }
      end.not_to(change { member.reload.slice(:first_name, :email) })

      expect(flash[:alert]).to eq('Only an Admin can change a login email.')
    end
  end

  describe 'files' do
    let(:blob) { other_template.documents_attachments.first.blob }

    it "refuses an expired link to someone else's file and opens one still valid" do
      sign_in(member)

      get expired_file_path(blob)
      expect(response).to have_http_status(:forbidden)

      head ActiveStorage::Blob.proxy_path(blob, expires_at: 1.hour.from_now)
      expect(response).to have_http_status(:ok)

      get expired_file_path(own_template.documents_attachments.first.blob)
      expect(response).to have_http_status(:ok)
    end

    it 'opens the file of their own clone once the link has expired, also after the original is unshared' do
      sign_in(member)
      other_template.update!(shared_with_team: true)
      post template_clone_index_path(other_template), params: { template: { name: 'My copy' } }

      clone = member.reload.templates.find_by!(name: 'My copy')
      expect(clone).to have_attributes(author_id: member.id, shared_with_team: false)

      other_template.update!(shared_with_team: false)

      get expired_file_path(clone.documents_attachments.first.blob)
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'API' do
    it "lists only their own and refuses someone else's" do
      api(:get, '/api/submissions')
      expect(response.parsed_body['data'].pluck('id')).to eq([own_submission.id])

      api(:get, '/api/submitters')
      expect(response.parsed_body['data'].pluck('submission_id')).to eq([own_submission.id])

      api(:get, '/api/templates')
      expect(response.parsed_body['data'].pluck('id')).to eq([own_template.id])

      %w[/api/events/form/completed /api/events/submission/completed].each do |path|
        api(:get, path)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body['data'].size).to eq(1)
        expect(response.body).not_to match(hidden_words)
      end

      submitter = other_submission.submitters.first

      [
        "/api/submissions/#{other_submission.id}", "/api/submissions/#{other_submission.id}/documents",
        "/api/submitters/#{submitter.id}", "/api/templates/#{other_template.id}"
      ].each do |path|
        api(:get, path)
        expect(response).to have_http_status(:forbidden), path
        expect(response.body).not_to match(hidden_words)
      end
    end

    it "does not list or filter by someone else's template" do
      ["/api/submitters?template_id=#{other_template.id}", "/api/submissions?template_id=#{other_template.id}",
       "/api/templates/#{other_template.id}/submissions", '/api/submissions?template_folder=Hidden%20Folder',
       '/api/templates?folder=Hidden%20Folder', '/api/submissions?q=hidden', '/api/submitters?q=hidden',
       '/api/templates?q=hidden'].each do |path|
        api(:get, path)
        expect(response.parsed_body['data'] || []).to eq([]), path
        expect(response.body).not_to match(hidden_words)
      end
    end

    it "changes nothing of someone else's" do
      submitter = other_submission.submitters.first
      state = lambda {
        [other_submission.reload.attributes, other_template.reload.attributes, submitter.reload.attributes,
         Submission.count, Template.count]
      }

      expect do
        [
          [:delete, "/api/submissions/#{other_submission.id}", {}],
          [:delete, "/api/submissions/#{other_submission.id}?permanently=true", {}],
          [:put, "/api/submissions/#{other_submission.id}", { archived: true }],
          [:put, "/api/submitters/#{submitter.id}", { email: 'new@example.com' }],
          [:put, "/api/templates/#{other_template.id}", { name: 'Taken' }],
          [:delete, "/api/templates/#{other_template.id}", {}],
          [:delete, "/api/templates/#{other_template.id}?permanently=true", {}],
          [:post, "/api/templates/#{other_template.id}/clone", { name: 'Taken' }],
          [:post, '/api/submissions', { template_id: other_template.id, submitters: [{ email: 'new@example.com' }] }],
          [:post, "/api/templates/#{other_template.id}/submissions", { submitters: [{ email: 'new@example.com' }] }],
          [:post, '/api/submissions/emails', { template_id: other_template.id, emails: 'new@example.com' }]
        ].each do |method, path, params|
          api(method, path, params:)
          expect(response).to have_http_status(:forbidden), "#{method} #{path} gave #{response.status}"
        end
      end.not_to(change(&state))
    end

    it 'archives, restores and sends their own, and deletes nothing for good' do
      api(:delete, "/api/submissions/#{own_submission.id}?permanently=true")
      expect(response).to have_http_status(:forbidden)
      api(:delete, "/api/templates/#{own_template.id}?permanently=true")
      expect(response).to have_http_status(:forbidden)
      expect([own_submission.reload.archived_at, own_template.reload.archived_at]).to eq([nil, nil])

      api(:delete, "/api/submissions/#{own_submission.id}")
      expect(own_submission.reload.archived_at).to be_present
      api(:put, "/api/submissions/#{own_submission.id}", params: { archived: false })
      expect(own_submission.reload.archived_at).to be_nil

      api(:delete, "/api/templates/#{own_template.id}")
      expect(own_template.reload.archived_at).to be_present
      api(:put, "/api/templates/#{own_template.id}", params: { archived: false })
      expect(own_template.reload.archived_at).to be_nil

      api(:post, '/api/submissions', params: { template_id: own_template.id, submitters: [{ email: 'n@example.com' }] })
      expect(response).to have_http_status(:ok)
      expect(Submission.last.created_by_user_id).to eq(member.id)

      api(:get, '/api/user')
      expect(response.parsed_body['id']).to eq(member.id)
    end

    it 'gives their document its template name, but not the folder of a template they cannot read' do
      create(:encrypted_config, account:, key: EncryptedConfig::ESIGN_CERTS_KEY,
                                value: GenerateCertificate.call.transform_values(&:to_pem))
      other_template.update!(shared_with_team: true)
      sent = build_submission(other_template, member, 'own-signer-two')
      other_template.update!(shared_with_team: false)

      ["/api/submissions/#{sent.id}", '/api/submissions', '/api/events/form/completed',
       '/api/events/submission/completed'].each do |path|
        api(:get, path)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('Hidden Template')
        expect(response.body).not_to include('Hidden Folder')
      end

      api(:get, "/api/submissions/#{sent.id}", user: admin)
      expect(response.parsed_body.dig('template', 'folder_name')).to eq('Hidden Folder')
    end
  end

  describe 'MCP' do
    let(:token) { member.mcp_tokens.create!(name: 'Mine').token }

    before { create(:account_config, account:, key: AccountConfig::ENABLE_MCP_KEY, value: true) }

    def tool(name, **arguments)
      post '/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name:, arguments: } }.to_json,
                   headers: { Authorization: "Bearer #{token}", 'Content-Type': 'application/json' }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(hidden_words)

      response.parsed_body['result']
    end

    def result(name, **)
      JSON.parse(tool(name, **)['content'].first['text'])
    end

    it "reaches only their own with every tool, whatever is asked for, and refuses someone else's" do
      expect(result('search_templates', q: '').pluck('id')).to eq([own_template.id])
      expect(result('search_templates', q: 'template').pluck('id')).to eq([own_template.id])
      expect(result('search_documents', q: 'signer').pluck('id')).to eq([own_submission.id])
      expect(result('search_documents', q: 'hidden')).to eq([])
      expect(tool('load_template', template_id: other_template.id)['isError']).to be(true)

      expect { tool('send_documents', template_id: other_template.id, submitters: [{ email: 'new@example.com' }]) }
        .not_to(change(Submission, :count))

      expect(result('load_template', template_id: own_template.id)['id']).to eq(own_template.id)

      result('send_documents', template_id: own_template.id, submitters: [{ email: 'new@example.com' }])
      expect(Submission.last).to have_attributes(created_by_user_id: member.id, source: 'mcp')

      result('create_template', name: 'Made by MCP')
      expect(Template.last).to have_attributes(author_id: member.id, shared_with_team: false)
    end
  end

  describe 'who owns a document nobody is recorded as having sent' do
    it "gives a public-link one to the template's author and leaves any other to Admins" do
      public_link = build_submission(own_template, nil, 'link-signer', source: :link)
      self_signed = build_submission(own_template, nil, 'hidden-signer-self', source: :self)
      sent_by_admin = build_submission(own_template, admin, 'hidden-signer-admin')
      no_template = build_submission(own_template, nil, 'hidden-signer-lost', source: :link)
      no_template.update_columns(template_id: nil, template_schema: [], template_fields: [])

      sign_in(member)

      get submission_path(public_link)
      expect(response).to have_http_status(:ok)

      [self_signed, sent_by_admin, no_template].each do |submission|
        get submission_path(submission)
        expect_refused
      end

      get template_path(own_template)
      expect(response.body).to include('link-signer')
      expect(response.body).not_to include('hidden-signer')

      get template_submissions_export_index_path(own_template, format: :csv)
      expect(response.body).to include('link-signer')
      expect(response.body).not_to include('hidden-signer')

      sign_in(admin)
      [public_link, self_signed, sent_by_admin, no_template].each do |submission|
        get submission_path(submission)
        expect(response).to have_http_status(:ok)
      end
    end

    it 'agrees between the check on one document and the query behind the lists' do
      %i[invite link self api].each do |source|
        [own_template, other_template].product([nil, member, admin]).each do |template, sender|
          build_submission(template, sender, 'any', source:)
        end
      end

      [Submission.order(:id), Submission.select_for_list.order(:id)].each do |submissions|
        checked = submissions.select { |submission| Ability.new(member).can?(:read, submission) }

        expect(checked.map(&:id)).to eq(Submission.accessible_by(Ability.new(member)).order(:id).ids)
      end
    end
  end

  describe 'a shared template' do
    before { other_template.update!(shared_with_team: true) }

    it 'can be read, sent from and cloned by a Member, but not changed' do
      sign_in(member)

      get template_path(other_template)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Hidden Template')
      expect(response.body).not_to include('hidden-signer')

      get folder_path(hidden_folder)
      expect(response).to have_http_status(:ok)

      get new_template_submission_path(other_template)
      expect(response.body).not_to include('hidden-signer', 'bcc_completed[]" value')

      post template_submissions_path(other_template), params: { emails: 'new@example.com' }
      expect(Submission.last).to have_attributes(created_by_user_id: member.id, template_id: other_template.id)

      api(:post, '/api/submissions',
          params: { template_id: other_template.id, submitters: [{ email: 'n@example.com' }] })
      expect(response).to have_http_status(:ok)

      api(:post, "/api/templates/#{other_template.id}/clone", params: { name: 'API copy' })
      expect(Template.find(response.parsed_body['id'])).to have_attributes(author_id: member.id,
                                                                           shared_with_team: false)

      expect do
        get edit_template_path(other_template)
        expect(response).to redirect_to(root_path)
        [
          [:patch, template_path(other_template), { template: { name: 'Taken' } }],
          [:delete, template_path(other_template), {}],
          [:put, template_folder_path(other_template), { name: 'Taken' }],
          [:post, template_share_link_path(other_template), { template: { shared_link: true } }],
          [:post, template_preferences_path(other_template),
           { template: { preferences: { submitters_order: 'random' } } }],
          [:put, template_team_sharing_path(other_template), { shared_with_team: false }]
        ].each do |method, path, params|
          public_send(method, path, params:)
          expect(response).to have_http_status(:forbidden).or(redirect_to(root_path)), "#{method} #{path}"
        end
        get template_versions_path(other_template)
        expect(response).to redirect_to(root_path)
        api(:put, "/api/templates/#{other_template.id}", params: { name: 'Taken' })
        expect(response).to have_http_status(:forbidden)
      end.not_to(change { other_template.reload.attributes })
    end

    it 'leaves the hidden parts of a shared template out of its page and send form' do
      other_template.update!(submitters: other_template.submitters + [{ 'name' => 'Second', 'uuid' => 'second' }])
      other_submission.update!(archived_at: Time.current, submitters_order: :random)
      order_box = -> { Nokogiri::HTML(response.body).at_css('input[type=checkbox][name="preserve_order"]') }
      sign_in(member)

      get template_path(other_template)
      expect(response.body).not_to include(template_archived_index_path(other_template))
      get new_template_submission_path(other_template)
      expect(order_box.call['checked']).to eq('checked')

      build_submission(other_template, member, 'own-signer-two',
                       archived_at: Time.current, submitters_order: :random)

      get template_path(other_template)
      expect(response.body).to include(template_archived_index_path(other_template))
      get new_template_submission_path(other_template)
      expect(order_box.call['checked']).to be_nil
    end
  end

  describe 'the start form of a shared template' do
    let(:submitter) { other_submission.submitters.first }
    let(:unknown_email) { 'nobody@example.com' }

    before do
      allow(Accounts).to receive(:can_send_emails?).and_return(true)
      allow(RateLimit).to receive(:call).and_return(true)
      other_template.update!(shared_with_team: true)
      other_submission.update!(source: :invite)
    end

    def unfinish(submission)
      submission.submitters.update_all(completed_at: nil)
      submission.update!(completed_at: nil)
    end

    def start(email, **)
      put(start_form_path(other_template.slug), params: { submitter: { email: }, ** })
    end

    # What the page answers, without the parts that differ from one new document to the next.
    def answer
      new_slug = Submitter.order(:id).last.slug

      [response.status, response.location.to_s.sub(new_slug, 'NEW'), flash.to_h, enqueued_codes]
    end

    def enqueued_codes
      Sidekiq::Job.jobs.count { |job| job['wrapped'].to_s == 'ActionMailer::MailDeliveryJob' }
    end

    it "answers for another sender's document as for an unknown email, finished or not" do
      sign_in(member)

      start(unknown_email)
      unknown = answer
      expect(unknown).to match([302, a_string_ending_with(submit_form_path('NEW')), {}, 0])

      expect(other_submission).to have_attributes(source: 'invite', created_by_user_id: admin.id)
      start(submitter.email)
      expect(answer).to eq(unknown)

      unfinish(other_submission)
      Submission.where.not(id: [other_submission.id, own_submission.id]).destroy_all
      start(submitter.email)
      expect(answer).to eq(unknown)
      expect(response.location).not_to include(submitter.slug)
      expect(Submission.last).to have_attributes(source: 'link', created_by_user_id: nil)
    end

    it "sends no code to another sender's signer and does not say that they are known" do
      unfinish(other_submission)
      sign_in(member)

      [unknown_email, submitter.email].each do |email|
        post start_form_email_2fa_send_index_path, params: { slug: other_template.slug, submitter: { email: } }
        expect(response).to redirect_to(start_form_path(other_template.slug))
      end

      expect(enqueued_codes).to eq(0)
    end

    it 'finds the documents they sent themselves' do
      sent = build_submission(other_template, member, 'own-signer-two', source: :invite)
      sign_in(member)

      start('own-signer-two@example.com')
      expect(response.location).to include(start_form_completed_path(other_template.slug))

      unfinish(sent)
      expect { start('own-signer-two@example.com') }.not_to change(Submission, :count)
      expect(response.body).to include('one_time_code')
    end

    it 'finds every document for an Admin, as before' do
      sign_in(create(:user, account:))

      start(submitter.email)
      expect(response.location).to include(start_form_completed_path(other_template.slug))
    end

    it 'works the same for everyone when the template has a public link, and hands over no unfinished document' do
      other_template.update!(shared_link: true)

      [member, nil].each do |person|
        reset!
        sign_in(person) if person

        start(submitter.email)
        expect(response.location).to include(start_form_completed_path(other_template.slug))
        get response.location
        expect(response).to have_http_status(:ok)
      end

      unfinish(other_submission)

      [member, nil].each do |person|
        reset!
        sign_in(person) if person

        expect { start(submitter.email) }.not_to change(Submission, :count)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('one_time_code')
        expect(response.body).not_to include(submitter.slug)
        expect(enqueued_codes).to eq(1)
        Sidekiq::Job.clear_all
      end
    end
  end

  # Someone else's template that was shared when the Member sent from it and is not any more.
  describe 'their own document from a template they can no longer read' do
    let!(:sent) do
      build_submission(other_template, member, 'own-signer-two', archived_at: Time.current, completed_at: nil)
        .tap { |submission| submission.update!(completed_at: nil) }
    end

    before { sign_in(member) }

    it 'opens, without a link to the template, and can be unarchived' do
      get submission_path(sent)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(submission_unarchive_index_path(sent))
      expect(response.body).not_to include(%("#{template_path(other_template)}"))

      sent.update!(archived_at: nil)
      get submissions_path

      expect(response.body).to include('own-signer-two')
      expect(response.body).not_to include(%("#{template_path(other_template)}"))
    end

    it 'does not confirm the name of its folder, or of one inside a folder they see, in a filter' do
      sent.update!(archived_at: nil)
      get submissions_path(folder: 'Hidden Folder')
      expect(response.body).not_to include('own-signer-two')

      own_template.folder.update!(name: 'Own Folder')
      hidden_folder.update!(parent_folder: own_template.folder)

      ['Own Folder', 'Own Folder / Hidden Folder'].each do |folder|
        get submissions_path(folder:)
        expect(response.body).not_to include('own-signer-two')
      end

      get submissions_path(folder: 'Own Folder')
      expect(response.body).to include('own-signer')

      sign_in(admin)
      get submissions_path(folder: 'Own Folder')
      expect(response.body).to include('own-signer-two')
    end

    it 'does not come up in the search of the folder the template is in' do
      sent.update!(archived_at: nil)
      build_template('Shared One', author: admin, folder: hidden_folder, shared_with_team: true)

      get folder_path(hidden_folder, q: 'own-signer-two')

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).css("a[href='#{submission_path(sent)}']")).to be_empty
    end
  end

  describe 'smaller places that could tell about someone else' do
    let(:mobile_app) { { 'User-Agent': 'Hotwire Native iOS' } }

    it "uses none of someone else's template in the API examples" do
      newest = build_template('Hidden Newest', author: admin)
      newest.update!(submitters: [newest.submitters.first.merge('name' => 'Hidden Role')])
      sign_in(member)

      get settings_api_index_path

      expect(response.body).to include(api_template_url(own_template))
      expect(response.body).not_to include(api_template_url(newest))
      expect(response.body).not_to match(/template_id[^\d]{1,20}#{newest.id}\b/)
      expect(response.body).not_to include('Hidden Role')

      own_template.destroy!
      get settings_api_index_path
      expect(response.body).to include(api_template_url(1))
    end

    it "offers no download on the completed page of someone else's document" do
      sign_in(member)

      { other_submission => false, own_submission => true }.each do |submission, offered|
        submitter = submission.submitters.first
        get submit_form_completed_path(submitter.slug)

        expect(response).to have_http_status(:ok)
        expect(response.body.include?(submit_form_documents_path(submitter.slug))).to be(offered)
      end
    end

    it "keeps the account's custom fields out of a Member's template builder" do
      create(:account_config, account:, key: AccountConfig::TEMPLATE_CUSTOM_FIELDS_KEY,
                              value: [{ name: 'Account Wide Field', type: 'text', uuid: SecureRandom.uuid }])

      { member => false, admin => true }.each do |person, shown|
        sign_in(person)
        get edit_template_path(own_template)

        expect(response).to have_http_status(:ok)
        expect(response.body.include?('Account Wide Field')).to be(shown)
      end
    end

    it "does not say in the mobile app's folder page that someone else has archived templates" do
      other_template.update!(archived_at: Time.current)
      sign_in(member)

      get folder_path(own_template.folder), headers: mobile_app
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(%(href="#{templates_archived_index_path}"))

      build_template('Own Archived', author: member, archived_at: Time.current)
      get folder_path(own_template.folder), headers: mobile_app
      expect(response.body).to include(%(href="#{templates_archived_index_path}"))
    end
  end

  describe 'a document nobody is recorded as having sent, for an Admin' do
    let(:lost) { build_submission(own_template, nil, 'lost-signer', source: :invite) }

    before { sign_in(admin) }

    it 'opens its event log' do
      get submission_events_path(lost)

      expect(response).to have_http_status(:ok)
    end

    it "shows a sender in the list only when there is one, not the template's author" do
      shown = lambda { |submission|
        get submissions_path
        Nokogiri::HTML(response.body).at_css("#submission_#{submission.id}").text
      }

      expect(shown.call(lost)).not_to include('Mary Member')

      lost.update!(source: :link)
      expect(shown.call(lost)).to include('Mary Member')

      lost.update!(created_by_user: admin)
      expect(shown.call(lost)).to include('Hidden Colleague')
    end
  end

  describe 'a role the app does not know' do
    let(:stranger) { create(:user, account:, role: 'editor') }

    it 'gets its own profile and nothing else, with no redirect loop' do
      sign_in(stranger)

      [root_path, submissions_path, templates_path, submission_path(other_submission), template_path(other_template),
       settings_users_path, settings_api_index_path, search_index_path(q: 'hidden'),
       settings_account_path].each do |path|
        get path
        expect(response).to redirect_to(settings_profile_index_path), path
      end

      get settings_profile_index_path
      expect(response).to have_http_status(:ok)

      %w[submissions submitters templates].each do |name|
        api(:get, "/api/#{name}", user: stranger)
        expect(response.parsed_body['data'].to_a).to eq([])
      end
    end

    it 'can still set up 2FA when the account forces it' do
      create(:account_config, account:, key: AccountConfig::FORCE_MFA, value: true)
      post user_session_path, params: { user: { email: stranger.email, password: 'strong_password' } }

      get settings_profile_index_path
      expect(response).to redirect_to(mfa_setup_path)
      get mfa_setup_path
      expect(response).to have_http_status(:ok)

      post mfa_setup_path, params: { otp_attempt: stranger.reload.current_otp }
      expect(stranger.reload.otp_required_for_login).to be(true)

      get settings_profile_index_path
      expect(response).to have_http_status(:ok)
    end
  end

  it 'leaves an Admin everything in the account' do
    sign_in(admin)

    [submission_path(own_submission), template_path(own_template), edit_template_path(own_template),
     template_preferences_path(own_template), settings_users_path, settings_account_path].each do |path|
      get path
      expect(response).to have_http_status(:ok), path
    end

    delete submission_path(own_submission, permanently: true)
    expect(Submission).not_to exist(own_submission.id)
    delete template_path(own_template, permanently: true)
    expect(Template).not_to exist(own_template.id)
  end
end
