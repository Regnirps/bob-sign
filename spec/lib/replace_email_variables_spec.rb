# frozen_string_literal: true

# BRAND-3: in emails, {submitter.first_name} falls back to "there" when the signer has no name.
# SIGN-3: also when the stripped name's first word contains "@" or "," (an email address as the
# name, "Smith, Jane"); a leading space no longer hides the first name.
# Everywhere else (document filenames) it stays as Submitter#first_name, as before.
# BRAND-6: with greeting_first_name: (the signed-copy job passes the recipient's own first name,
# or "there" for a copy shared by several signers) it reads that value in an email; it defaults
# to nil, so every other caller is unchanged.
# UPD-344 (DocuSeal 3.4.4): custom email content passes markdown_escape: true, so a value such as
# a signer's name is shown as typed and never becomes a link or emphasis; the BRAND-6 greeting
# keeps working with it.
RSpec.describe ReplaceEmailVariables do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, only_field_types: %w[text]) }
  let(:submission) { create(:submission, template:, created_by_user: user) }
  let(:markdown_name) { 'Jo *Bold* [x](https://evil.example)' }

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

  describe '{submitter.first_name} with greeting_first_name' do
    it 'reads the given greeting in an email, even when the signer has a first name' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('Hi {submitter.first_name},', submitter, email: true, greeting_first_name: 'there'))
        .to eq('Hi there,')
      expect(render('Hi {submitter.first_name},', submitter, email: true, greeting_first_name: 'Grace'))
        .to eq('Hi Grace,')
      expect(render('<p>Hi {submitter.first_name},</p>', submitter,
                    email: true, greeting_first_name: 'there', html_escape: true))
        .to eq('<p>Hi there,</p>')
    end

    it 'html-escapes the given greeting like any other value' do
      expect(render('<p>Hi {submitter.first_name},</p>', submitter_named('Ada Lovelace'),
                    email: true, greeting_first_name: '<b>', html_escape: true))
        .to eq('<p>Hi &lt;b&gt;,</p>')
    end

    it "keeps the signer's own first name by default and with greeting_first_name: nil" do
      submitter = submitter_named('Ada Lovelace')

      expect(render('Hi {submitter.first_name},', submitter, email: true)).to eq('Hi Ada,')
      expect(render('Hi {submitter.first_name},', submitter, email: true, greeting_first_name: nil)).to eq('Hi Ada,')
    end

    it 'leaves {submitter.first_name} outside an email unchanged' do
      expect(render('[{submitter.first_name}]', submitter_named('Ada Lovelace'), greeting_first_name: 'there'))
        .to eq('[Ada]')
    end

    it 'leaves the other variables unchanged' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('{submitter.name}', submitter, email: true, greeting_first_name: 'there')).to eq('Ada Lovelace')
      expect(render('{submitter.email}', submitter, email: true, greeting_first_name: 'there'))
        .to eq('signer@example.com')
      expect(render('{submitters[1].first_name}', submitter, email: true, greeting_first_name: 'there')).to eq('Ada')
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

    it 'keeps the first name for callers that do not pass greeting_first_name (e.g. the resend button)' do
      mail = SubmitterMailer.documents_copy_email(submitter_named('Ada Lovelace'), sig: true)

      expect(mail.subject).to eq('Ada, your signed copy')
      expect(html_of(mail)).to include('<p>Hi Ada,</p>')
    end

    it 'reads the given greeting_first_name in the subject and body' do
      mail = SubmitterMailer.documents_copy_email(submitter_named('Ada Lovelace'),
                                                  to: 'a@example.com, b@example.com', greeting_first_name: 'there')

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

  describe '{submitter.first_name} with markdown_escape (UPD-344)' do
    it 'reads the plain greeting exactly as before' do
      submitter = submitter_named('Avery Quill', email: 'avery@example.com')

      expect(render('Hi {submitter.first_name},', submitter, email: true, markdown_escape: true)).to eq('Hi Avery,')
      expect(render('Hi {submitter.first_name},', submitter,
                    email: true, greeting_first_name: 'Avery', markdown_escape: true))
        .to eq('Hi Avery,')
      expect(render('Hi {submitter.first_name},', submitter,
                    email: true, greeting_first_name: 'there', markdown_escape: true))
        .to eq('Hi there,')
      expect(render('Hi {submitter.first_name},', submitter_named(nil), email: true, markdown_escape: true))
        .to eq('Hi there,')
      expect(render('Hi {submitter.first_name},', submitter_named('Smith, Jane'), email: true, markdown_escape: true))
        .to eq('Hi there,')
    end

    it 'escapes markdown characters in the greeting, the given greeting and other values' do
      submitter = submitter_named('*Jo* Roe', email: 'jo@example.com')

      expect(render('Hi {submitter.first_name},', submitter, email: true, markdown_escape: true))
        .to eq('Hi &#42;Jo&#42;,')
      expect(render('Hi {submitter.first_name},', submitter,
                    email: true, greeting_first_name: '[x](/y)', markdown_escape: true))
        .to eq('Hi &#91;x&#93;(/y),')
      expect(render('{submitter.name}', submitter_named(markdown_name), email: true, markdown_escape: true))
        .to eq('Jo &#42;Bold&#42; &#91;x&#93;(https://evil.example)')
    end

    it 'does not escape without markdown_escape' do
      expect(render('Hi {submitter.first_name},', submitter_named('*Jo* Roe'), email: true)).to eq('Hi *Jo*,')
    end
  end

  describe 'custom email content with a markdown-like signer name (UPD-344)' do
    before do
      template.update!(preferences: { 'documents_copy_email_attach_documents' => false,
                                      'documents_copy_email_attach_audit' => false })
      create(:account_config, account:, key: AccountConfig::SUBMITTER_DOCUMENTS_COPY_EMAIL_KEY,
                              value: { 'subject' => 'Your signed copy',
                                       'body' => "Hi {submitter.first_name},\n\nSigned by {submitter.name}." })
    end

    def html_of(mail)
      mail.html_part ? mail.html_part.body.to_s : mail.body.to_s
    end

    def text_of(html)
      Nokogiri::HTML(html).text
    end

    it 'keeps the plain-name greeting and body as before' do
      html = html_of(SubmitterMailer.documents_copy_email(submitter_named('Avery Quill'), sig: true))

      expect(html).to include('<p>Hi Avery,</p>')
      expect(html).to include('<p>Signed by Avery Quill.</p>')
    end

    it 'keeps "there" for a copy shared by several signers' do
      html = html_of(SubmitterMailer.documents_copy_email(submitter_named('Avery Quill'),
                                                          to: 'a@example.com, b@example.com',
                                                          greeting_first_name: 'there'))

      expect(html).to include('<p>Hi there,</p>')
    end

    it 'shows the name as typed, never as a hidden link or emphasis' do
      html = html_of(SubmitterMailer.documents_copy_email(submitter_named('*Jo* Bold [x](/evil)'), sig: true))

      expect(html).not_to include('<em>')
      expect(html).not_to include('<strong>')
      expect(html).not_to include('<a href="/evil"')
      expect(text_of(html)).to include('Hi *Jo*,')
      expect(text_of(html)).to include('Signed by *Jo* Bold [x](/evil).')
    end

    it 'does not turn a markdown link in the name into a link with other text' do
      html = html_of(SubmitterMailer.documents_copy_email(submitter_named(markdown_name), sig: true))

      expect(html).not_to include('<em>')
      expect(html).not_to include('>x</a>')
      expect(text_of(html)).to include('Hi Jo,')
      expect(text_of(html)).to include('Signed by Jo *Bold* [x](https://evil.example).')
    end

    it 'renders the same name as a link and emphasis without the escape, which is what it prevents' do
      html = MarkdownToHtml.call(render('Signed by {submitter.name}.', submitter_named(markdown_name), email: true))

      expect(html).to include('<em>Bold</em>')
      expect(html).to include('<a href="https://evil.example">x</a>')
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
