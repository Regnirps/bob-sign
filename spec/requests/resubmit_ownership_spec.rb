# frozen_string_literal: true

# BOB Pro: whose document a self-signed or resubmitted one is, and who hears about it.
describe 'Self-signing and signing again' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:sender) { create(:user, :member, account:) }
  let(:other_sender) { create(:user, :member, account:) }
  let(:template) { create(:template, account:, author:, only_field_types: %w[text], shared_with_team: true) }

  before do
    create(:encrypted_config, account:, key: EncryptedConfig::ESIGN_CERTS_KEY,
                              value: GenerateCertificate.call.transform_values(&:to_pem))
  end

  def last_submission
    Submission.order(:id).last
  end

  def build_row(created_by_user:, source:, email: 'signer@example.com', completed_at: nil, **attrs)
    row = create(:submission, template:, created_by_user:, source:, **attrs)
    create(:submitter, submission: row, uuid: template.submitters.first['uuid'], email:, completed_at:)
    row.update!(completed_at:) if completed_at
    row
  end

  def signed(**)
    build_row(completed_at: 1.hour.ago, **)
  end

  def resubmit(submission)
    put resubmit_form_path, params: { resubmit: submission.submitters.first.slug }
  end

  # The template's second party is "the submission requester".
  def add_requester_party
    template.submitters << { 'name' => 'Requester', 'uuid' => SecureRandom.uuid, 'is_requester' => true }
    template.save!
  end

  def emails_to(person)
    ActionMailer::Base.deliveries.select { |mail| mail.to.to_a.include?(person.email) }
  end

  describe "a signer's resubmit" do
    it "belongs to the sender of the original, and the template's author sees and gets nothing" do
      template.update!(author: other_sender)
      resubmit(signed(created_by_user: sender, source: :invite))

      expect(last_submission).to have_attributes(created_by_user_id: sender.id, source: 'link', completed_at: nil)

      submitter = last_submission.submitters.first
      expect(response).to redirect_to(submit_form_path(submitter.slug))

      submitter.update!(completed_at: Time.current)
      last_submission.update!(completed_at: Time.current, template_schema: template.schema,
                              template_fields: template.fields)
      ActionMailer::Base.deliveries.clear
      Sidekiq.testing!(:inline) { ProcessSubmitterCompletionJob.new.perform('submitter_id' => submitter.id) }

      expect(emails_to(sender).size).to eq(1)
      expect(emails_to(other_sender)).to be_empty

      { sender => :ok, other_sender => :found }.each do |person, status|
        sign_in(person)
        get submission_path(last_submission)
        expect(response).to have_http_status(status)
      end
    end

    it 'tells the sender, not the author, when it is declined' do
      template.update!(author: other_sender)
      resubmit(signed(created_by_user: sender, source: :invite))
      ActionMailer::Base.deliveries.clear

      Sidekiq.testing!(:inline) do
        post submit_form_decline_index_path(last_submission.submitters.first.slug), params: { reason: 'No' }
      end

      expect(emails_to(sender).size).to eq(1)
      expect(emails_to(other_sender)).to be_empty
    end

    it 'tells nobody when a document with no recorded sender is declined' do
      submission = build_row(created_by_user: nil, source: :self)
      submitter = submission.submitters.first

      Sidekiq.testing!(:inline) do
        post submit_form_decline_index_path(submitter.slug), params: { reason: 'No' }
      end

      expect(submitter.reload.declined_at).to be_present
      expect(ActionMailer::Base.deliveries).to be_empty

      submission.update!(source: :link)
      submitter.update!(declined_at: nil)
      Sidekiq.testing!(:inline) { post submit_form_decline_index_path(submitter.slug) }
      expect(emails_to(author).size).to eq(1)
    end

    it 'keeps an original nobody is recorded as having sent out of reach of the author' do
      %i[self invite].each do |source|
        reset!
        resubmit(signed(created_by_user: nil, source:))

        expect(last_submission).to have_attributes(created_by_user_id: nil, source: source.to_s)
        expect(last_submission.owner).to be_nil
      end
    end

    it "gives a public-link one to the template's author, as before" do
      resubmit(signed(created_by_user: nil, source: :link))

      expect(last_submission).to have_attributes(created_by_user_id: nil, source: 'link', owner: author)
    end

    it "reuses its own unfinished row, never a public-link one or another sender's" do
      original = signed(created_by_user: sender, source: :invite)

      [build_row(created_by_user: nil, source: :link),
       build_row(created_by_user: other_sender, source: :link)].each do |unfinished|
        reset!
        stub_start_cookie(unfinished)
        expect { resubmit(original) }.to change(Submission, :count).by(1)
        expect(last_submission.created_by_user_id).to eq(sender.id)
      end

      again = last_submission
      expect { resubmit(original) }.not_to change(Submission, :count)
      expect(response).to redirect_to(submit_form_path(again.submitters.first.slug))
    end

    # The browser that last opened this row through a start form.
    def stub_start_cookie(submission)
      request = ActionDispatch::TestRequest.create
      request.cookie_jar.encrypted[:start_form_slug] = submission.submitters.first.slug
      cookies[:start_form_slug] = CGI.escape(request.cookie_jar[:start_form_slug])
    end
  end

  describe 'self-signing' do
    it 'records who did it, and carries on with their own unfinished row' do
      sign_in(sender)

      put start_form_self_path(template)
      expect(last_submission).to have_attributes(created_by_user_id: sender.id, source: 'self')
      expect(last_submission.submitters.first.email).to eq(sender.email)

      expect { put start_form_self_path(template) }.not_to change(Submission, :count)
    end

    it "reuses neither a past row without a sender nor another person's row re-addressed to them" do
      past = build_row(created_by_user: nil, source: :self, email: sender.email)
      readdressed = build_row(created_by_user: other_sender, source: :self, email: sender.email)

      sign_in(sender)
      expect { put start_form_self_path(template) }.to change(Submission, :count).by(1)

      expect(last_submission.created_by_user_id).to eq(sender.id)
      expect([past, readdressed]).not_to include(last_submission)
    end
  end

  describe 'a template with a requester party' do
    before do
      template.update!(author: other_sender)
      add_requester_party
    end

    def requester_email
      last_submission.submitters.find_by!(uuid: template.submitters.last['uuid']).email
    end

    it 'fills it with the person who self-signs, also an Admin on a Member’s template' do
      sign_in(author)
      put start_form_self_path(template)

      expect(requester_email).to eq(author.email)
    end

    it "fills it with the sender on a resubmit, and with the template's author only for a public link" do
      resubmit(signed(created_by_user: sender, source: :invite))
      expect(requester_email).to eq(sender.email)

      reset!
      resubmit(signed(created_by_user: nil, source: :link))
      expect(requester_email).to eq(other_sender.email)
    end

    it 'refuses a resubmit with no recorded sender, in plain words' do
      original = signed(created_by_user: nil, source: :self)

      expect { resubmit(original) }.not_to change(Submission, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('it has no recorded sender')
    end
  end

  it "sends a signer's email from the account when nobody is recorded as having sent the document" do
    submission = build_row(created_by_user: nil, source: :self)
    mail = SubmitterMailer.invitation_email(submission.submitters.first)

    expect(mail[:from].value).to include(account.name)
    expect(mail.reply_to).to be_blank

    submission.update!(created_by_user: sender)
    mail = SubmitterMailer.invitation_email(submission.submitters.first.reload)

    expect(mail[:from].value).to include(sender.full_name)
    expect(mail.reply_to).to eq([sender.email])
  end
end
