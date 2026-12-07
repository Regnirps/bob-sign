# frozen_string_literal: true

# BRAND-3: in emails, {submitter.first_name} falls back to "there" when the signer has no name.
# SIGN-3: also when the stripped name's first word contains "@" or "," (an email address as the
# name, "Smith, Jane"); a leading space no longer hides the first name.
# Everywhere else (document filenames) it stays as Submitter#first_name, as before.
# BRAND-6: with shared_copy: true (one signed copy emailed to several signers) it reads "there";
# shared_copy defaults to false, so every other caller is unchanged.
RSpec.describe ReplaceEmailVariables do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, only_field_types: %w[text]) }
  let(:submission) { create(:submission, template:, created_by_user: user) }

  def submitter_named(name, email: 'signer@example.com')
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], name:, email:)
  end

  # strip_attributes strips names on save, so a name with outer whitespace is set in memory.
  def submitter_with_unsaved_name(name)
    submitter_named('placeholder').tap { |submitter| submitter.name = name }
  end

  def render(text, submitter, **)
    described_class.call(text, submitter:, **)
  end

  describe '{submitter.first_name} in an email' do
    it 'reads "Hi there," when the signer has no name' do
      expect(render('Hi {submitter.first_name},', submitter_named(nil), email: true)).to eq('Hi there,')
    end

    it 'reads "Hi there," when the name is blank' do
      expect(render('Hi {submitter.first_name},', submitter_named(''), email: true)).to eq('Hi there,')
      expect(render('Hi {submitter.first_name},', submitter_named('   '), email: true)).to eq('Hi there,')
    end

    it 'uses the first name when there is one' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('Hi {submitter.first_name},', submitter, email: true)).to eq('Hi Ada,')
      expect(render('Hi {{submitter.first_name}},', submitter, email: true)).to eq('Hi Ada,')
    end

    it 'strips the name first, so a leading space still gives the first name' do
      expect(render('Hi {submitter.first_name},', submitter_with_unsaved_name('  Ada Lovelace '), email: true))
        .to eq('Hi Ada,')
      expect(render('Hi {submitter.first_name},', submitter_with_unsaved_name("\tAda"), email: true)).to eq('Hi Ada,')
      expect(render('Hi {submitter.first_name},', submitter_named(' Ada Lovelace'), email: true)).to eq('Hi Ada,')
    end

    it 'reads "Hi there," for a "Last, First" name instead of "Hi Smith,,"' do
      expect(render('Hi {submitter.first_name},', submitter_named('Smith, Jane'), email: true)).to eq('Hi there,')
      expect(render('Hi {submitter.first_name},', submitter_named('Smith,Jane'), email: true)).to eq('Hi there,')
    end

    it 'reads "Hi there," when the name is an email address' do
      expect(render('Hi {submitter.first_name},', submitter_named('jane.roe@example.com'), email: true))
        .to eq('Hi there,')
      expect(render('Hi {submitter.first_name},', submitter_named('jane@example.com Roe'), email: true))
        .to eq('Hi there,')
    end

    it 'keeps a title as the first word, without parsing it' do
      expect(render('Hi {submitter.first_name},', submitter_named('Dr. Jane Roe'), email: true)).to eq('Hi Dr.,')
    end

    it 'falls back the same way in HTML' do
      text = render('<p>Hi {submitter.first_name},</p>', submitter_named(nil), email: true, html_escape: true)

      expect(text).to eq('<p>Hi there,</p>')
    end

    it 'still escapes a real first name in HTML' do
      text = render('Hi {submitter.first_name},', submitter_named('<b>Ada</b> L'), email: true, html_escape: true)

      expect(text).to eq('Hi &lt;b&gt;Ada&lt;/b&gt;,')
    end
  end

  describe '{submitter.first_name} in a sent email' do
    before do
      create(:account_config, account:, key: AccountConfig::SUBMITTER_INVITATION_EMAIL_KEY,
                              value: { 'subject' => '{submitter.first_name}, please sign',
                                       'body' => "Hi {submitter.first_name},\n\nPlease sign.\n\n{submitter.link}" })
    end

    it 'reads "there" in the subject and body for a signer with no name' do
      mail = SubmitterMailer.invitation_email(submitter_named(nil))
      html = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

      expect(mail.subject).to eq('there, please sign')
      expect(html).to include('<p>Hi there,</p>')
    end

    it 'uses the first name when there is one' do
      mail = SubmitterMailer.invitation_email(submitter_named('Ada Lovelace'))
      html = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

      expect(mail.subject).to eq('Ada, please sign')
      expect(html).to include('<p>Hi Ada,</p>')
    end
  end

  describe '{submitter.first_name} in a signed copy shared by several signers' do
    it 'reads "there" with shared_copy: true, even when the signer has a first name' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('Hi {submitter.first_name},', submitter, email: true, shared_copy: true)).to eq('Hi there,')
      expect(render('<p>Hi {submitter.first_name},</p>', submitter, email: true, shared_copy: true, html_escape: true))
        .to eq('<p>Hi there,</p>')
    end

    it 'keeps the first name by default and with shared_copy: false' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('Hi {submitter.first_name},', submitter, email: true)).to eq('Hi Ada,')
      expect(render('Hi {submitter.first_name},', submitter, email: true, shared_copy: false)).to eq('Hi Ada,')
    end

    it 'leaves {submitter.first_name} outside an email unchanged' do
      expect(render('[{submitter.first_name}]', submitter_named('Ada Lovelace'), shared_copy: true)).to eq('[Ada]')
    end

    it 'leaves the other variables unchanged' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('{submitter.name}', submitter, email: true, shared_copy: true)).to eq('Ada Lovelace')
      expect(render('{submitter.email}', submitter, email: true, shared_copy: true)).to eq('signer@example.com')
      expect(render('{submitters[1].first_name}', submitter, email: true, shared_copy: true)).to eq('Ada')
    end
  end

  describe '{submitter.first_name} in a sent signed copy' do
    before do
      template.update!(preferences: { 'documents_copy_email_attach_documents' => false,
                                      'documents_copy_email_attach_audit' => false })
      create(:account_config, account:, key: AccountConfig::SUBMITTER_DOCUMENTS_COPY_EMAIL_KEY,
                              value: { 'subject' => '{submitter.first_name}, your signed copy',
                                       'body' => "Hi {submitter.first_name},\n\nHere is your signed copy." })
    end

    def html_of(mail)
      mail.html_part ? mail.html_part.body.to_s : mail.body.to_s
    end

    it 'keeps the first name for callers that do not pass shared_copy (e.g. the resend button)' do
      mail = SubmitterMailer.documents_copy_email(submitter_named('Ada Lovelace'), sig: true)

      expect(mail.subject).to eq('Ada, your signed copy')
      expect(html_of(mail)).to include('<p>Hi Ada,</p>')
    end

    it 'reads "there" in the subject and body with shared_copy: true' do
      mail = SubmitterMailer.documents_copy_email(submitter_named('Ada Lovelace'),
                                                  to: 'a@example.com, b@example.com', shared_copy: true)

      expect(mail.subject).to eq('there, your signed copy')
      expect(html_of(mail)).to include('<p>Hi there,</p>')
      expect(html_of(mail)).not_to include('Ada')
    end

    it 'keeps the first name in the other emails that share the custom content partial' do
      create(:account_config, account:, key: AccountConfig::SUBMITTER_INVITATION_EMAIL_KEY,
                              value: { 'subject' => 'Sign',
                                       'body' => "Hi {submitter.first_name},\n\n{submitter.link}" })

      expect(html_of(SubmitterMailer.invitation_email(submitter_named('Ada Lovelace')))).to include('<p>Hi Ada,</p>')
    end
  end

  describe '{submitter.first_name} outside an email' do
    it 'stays empty for a signer with no name, as before' do
      expect(render('Hi {submitter.first_name},', submitter_named(nil))).to eq('Hi ,')
      expect(render('[{submitter.first_name}]', submitter_named(''))).to eq('[]')
    end

    it 'keeps Submitter#first_name for the names the email greeting replaces' do
      expect(render('[{submitter.first_name}]', submitter_named('Smith, Jane'))).to eq('[Smith,]')
      expect(render('[{submitter.first_name}]', submitter_named('jane.roe@example.com')))
        .to eq('[jane.roe@example.com]')
      expect(render('[{submitter.first_name}]', submitter_with_unsaved_name(' Ada Lovelace'))).to eq('[]')
      expect(submitter_named('Smith, Jane').first_name).to eq('Smith,')
    end

    it 'keeps document filenames as before' do
      blob = template.documents.first.blob
      format = '{document.name} {submitter.first_name}'

      expect(Submitters.build_document_filename(submitter_named(nil), blob, format)).to eq('sample-document .pdf')
      expect(Submitters.build_document_filename(submitter_named('Ada Lovelace'), blob, format))
        .to eq('sample-document Ada.pdf')
      expect(Submitters.build_document_filename(submitter_named('Smith, Jane'), blob, format))
        .to eq('sample-document Smith,.pdf')
    end
  end

  describe 'other variables' do
    it 'are unchanged for a signer with no name' do
      submitter = submitter_named(nil)

      expect(render('{submitter.name}', submitter, email: true)).to eq('signer@example.com')
      expect(render('[{submitter.email}]', submitter, email: true)).to eq('[signer@example.com]')
      expect(render('[{submitters[1].first_name}]', submitter, email: true)).to eq('[]')
      expect(render('[{submitters[1].name}]', submitter, email: true)).to eq('[]')
    end

    it 'are unchanged for a "Last, First" or email-address name' do
      submitter = submitter_named('Smith, Jane')

      expect(render('{submitter.name}', submitter, email: true)).to eq('Smith, Jane')
      expect(render('{submitters[1].first_name}', submitter, email: true)).to eq('Smith,')
      expect(render('{submitter.name}', submitter_named('jane.roe@example.com'), email: true))
        .to eq('jane.roe@example.com')
    end

    it 'are unchanged for a signer with a name' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('{submitter.name}', submitter, email: true)).to eq('Ada Lovelace')
      expect(render('{submitters[1].first_name}', submitter, email: true)).to eq('Ada')
      expect(render('Hi there,', submitter, email: true)).to eq('Hi there,')
    end
  end
end
