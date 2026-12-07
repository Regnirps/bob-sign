# frozen_string_literal: true

RSpec.describe ProcessSubmitterCompletionJob do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, template:, created_by_user: user) }
  let(:submitter) { create(:submitter, submission:, uuid: SecureRandom.uuid, completed_at: Time.current) }

  before do
    create(:encrypted_config, key: EncryptedConfig::ESIGN_CERTS_KEY,
                              value: GenerateCertificate.call.transform_values(&:to_pem))

    Submissions.maybe_update_completed_at(submitter.submission)
  end

  describe '#perform' do
    it 'creates a completed submitter' do
      expect do
        described_class.new.perform('submitter_id' => submitter.id)
      end.to change(CompletedSubmitter, :count).by(1)

      completed_submitter = CompletedSubmitter.last
      submitter.reload

      expect(completed_submitter.submitter_id).to eq(submitter.id)
      expect(completed_submitter.submission_id).to eq(submitter.submission_id)
      expect(completed_submitter.account_id).to eq(submitter.submission.account_id)
      expect(completed_submitter.template_id).to eq(submitter.submission.template_id)
      expect(completed_submitter.source).to eq(submitter.submission.source)
    end

    it 'creates a completed document' do
      expect do
        described_class.new.perform('submitter_id' => submitter.id)
      end.to change(CompletedDocument, :count).by(1)

      completed_document = CompletedDocument.last

      expect(completed_document.submitter_id).to eq(submitter.id)
      expect(completed_document.sha256).to be_present
      expect(completed_document.sha256).to eq(submitter.documents.first.metadata['sha256'])
    end

    it 'raises an error if the submitter is not found' do
      expect do
        described_class.new.perform('submitter_id' => 'invalid_id')
      end.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  # BRAND-6 (DECISIONS 2026-12-07 (e)): one signed copy sent to several signers in a single email
  # greets "Hi there" instead of the last signer's first name. One email per signer
  # (bcc_recipients), and one email to a single signer, greet that recipient by their own first
  # name (SIGN-3 fallback "there"), not the completing signer's.
  describe '#enqueue_copy_emails', sidekiq: :inline do
    let(:signer_names) { ['Ada Lovelace', 'Grace Hopper', 'Alan Turing'] }
    let(:deliveries) { ActionMailer::Base.deliveries }

    # One submission whose signers complete in the order given; the last one completes it.
    def create_signers(names)
      copy_template = create(:template, account:, author: user, submitter_count: names.size,
                                        only_field_types: %w[text],
                                        preferences: { 'documents_copy_email_attach_documents' => false,
                                                       'documents_copy_email_attach_audit' => false })
      copy_submission = create(:submission, template: copy_template, created_by_user: user)

      names.each_with_index.map do |name, index|
        create(:submitter, submission: copy_submission, uuid: copy_template.submitters[index]['uuid'], name:,
                           email: "#{name.split.first.downcase.delete(',')}@example.com",
                           completed_at: Time.current - (names.size - index).minutes)
      end
    end

    def set_copy_email_config(**value)
      create(:account_config, account:, key: AccountConfig::SUBMITTER_DOCUMENTS_COPY_EMAIL_KEY,
                              value: { 'subject' => '{submitter.first_name}, your signed copy',
                                       'body' => "Hi {submitter.first_name},\n\nHere is your signed copy." }
                                       .merge(value.stringify_keys))
    end

    def enqueue_copy_emails(completing_signer)
      configs = AccountConfigs.find_or_initialize_for_key(account, AccountConfig::SUBMITTER_DOCUMENTS_COPY_EMAIL_KEY)

      described_class.new.enqueue_copy_emails(completing_signer, configs)
    end

    def html_of(mail)
      mail.html_part ? mail.html_part.body.to_s : mail.body.to_s
    end

    before { deliveries.clear }

    it 'greets "Hi there" in the subject and body of one copy shared by several signers' do
      set_copy_email_config
      signers = create_signers(signer_names)

      enqueue_copy_emails(signers.last)

      expect(deliveries.size).to eq(1)

      mail = deliveries.first

      expect(mail.to).to eq(%w[ada@example.com grace@example.com alan@example.com])
      expect(mail.subject).to eq('there, your signed copy')
      expect(html_of(mail)).to include('<p>Hi there,</p>')
      expect(html_of(mail)).not_to include('Alan')
    end

    it 'greets "Hi there" when the shared copy goes to two signers' do
      set_copy_email_config
      signers = create_signers(signer_names.first(2))

      enqueue_copy_emails(signers.last)

      expect(deliveries.size).to eq(1)
      expect(deliveries.first.subject).to eq('there, your signed copy')
      expect(html_of(deliveries.first)).to include('<p>Hi there,</p>')
    end

    it 'keeps the default copy email, which already greets "Hi there", for several signers' do
      signers = create_signers(signer_names)

      enqueue_copy_emails(signers.last)

      expect(deliveries.size).to eq(1)
      expect(deliveries.first.subject).to eq('Your document copy')
      expect(html_of(deliveries.first)).to include('<p>Hi there,</p>')
    end

    it 'keeps the first name when the copy goes to one signer' do
      set_copy_email_config
      signer = create_signers(['Ada Lovelace']).first

      enqueue_copy_emails(signer)

      expect(deliveries.size).to eq(1)
      expect(deliveries.first.to).to eq(%w[ada@example.com])
      expect(deliveries.first.subject).to eq('Ada, your signed copy')
      expect(html_of(deliveries.first)).to include('<p>Hi Ada,</p>')
    end

    it 'keeps the first name when only one of several signers gets the copy' do
      set_copy_email_config
      signers = create_signers(signer_names)
      signers.first(2).each { |signer| signer.update!(preferences: { 'send_email' => false }) }

      enqueue_copy_emails(signers.last)

      expect(deliveries.size).to eq(1)
      expect(deliveries.first.to).to eq(%w[alan@example.com])
      expect(deliveries.first.subject).to eq('Alan, your signed copy')
      expect(html_of(deliveries.first)).to include('<p>Hi Alan,</p>')
    end

    it 'greets the one remaining recipient by their own first name when the completing signer opted out' do
      set_copy_email_config
      signers = create_signers(signer_names.first(2))
      signers.last.update!(preferences: { 'send_email' => false })

      enqueue_copy_emails(signers.last)

      expect(deliveries.size).to eq(1)

      mail = deliveries.first

      expect(mail.to).to eq(%w[ada@example.com])
      expect(mail.subject).to eq('Ada, your signed copy')
      expect(html_of(mail)).to include('<p>Hi Ada,</p>')
      expect(html_of(mail)).not_to include('Grace')
    end

    it 'keeps the SIGN-3 fallback for one signer with no usable first name' do
      set_copy_email_config
      signer = create_signers(['Smith, Jane']).first

      enqueue_copy_emails(signer)

      expect(deliveries.first.subject).to eq('there, your signed copy')
      expect(html_of(deliveries.first)).to include('<p>Hi there,</p>')
    end

    it 'greets each recipient by their own first name when bcc_recipients sends one email per signer' do
      set_copy_email_config(bcc_recipients: true)
      signers = create_signers(signer_names)

      enqueue_copy_emails(signers.last)

      expect(deliveries.size).to eq(3)
      expect(deliveries.map(&:to)).to eq([%w[ada@example.com], %w[grace@example.com], %w[alan@example.com]])
      expect(deliveries.map(&:subject)).to eq(['Ada, your signed copy', 'Grace, your signed copy',
                                               'Alan, your signed copy'])
      expect(deliveries.map { |mail| html_of(mail) })
        .to match([include('<p>Hi Ada,</p>'), include('<p>Hi Grace,</p>'), include('<p>Hi Alan,</p>')])
      expect(html_of(deliveries.first)).not_to include('Alan')
    end

    it 'keeps the SIGN-3 fallback for a recipient with no usable first name when bcc_recipients is on' do
      set_copy_email_config(bcc_recipients: true)
      signers = create_signers(['Smith, Jane', 'Alan Turing'])

      enqueue_copy_emails(signers.last)

      expect(deliveries.map(&:to)).to eq([%w[smith@example.com], %w[alan@example.com]])
      expect(deliveries.map(&:subject)).to eq(['there, your signed copy', 'Alan, your signed copy'])
      expect(html_of(deliveries.first)).to include('<p>Hi there,</p>')
      expect(html_of(deliveries.last)).to include('<p>Hi Alan,</p>')
    end
  end
end
