# frozen_string_literal: true

# BRAND-3: in emails, {submitter.first_name} falls back to "there" when the signer has no name.
# Everywhere else (document filenames) it stays empty, as before.
RSpec.describe ReplaceEmailVariables do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, only_field_types: %w[text]) }
  let(:submission) { create(:submission, template:, created_by_user: user) }

  def submitter_named(name, email: 'signer@example.com')
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], name:, email:)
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

  describe '{submitter.first_name} outside an email' do
    it 'stays empty for a signer with no name, as before' do
      expect(render('Hi {submitter.first_name},', submitter_named(nil))).to eq('Hi ,')
      expect(render('[{submitter.first_name}]', submitter_named(''))).to eq('[]')
    end

    it 'keeps document filenames as before' do
      blob = template.documents.first.blob
      format = '{document.name} {submitter.first_name}'

      expect(Submitters.build_document_filename(submitter_named(nil), blob, format)).to eq('sample-document .pdf')
      expect(Submitters.build_document_filename(submitter_named('Ada Lovelace'), blob, format))
        .to eq('sample-document Ada.pdf')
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

    it 'are unchanged for a signer with a name' do
      submitter = submitter_named('Ada Lovelace')

      expect(render('{submitter.name}', submitter, email: true)).to eq('Ada Lovelace')
      expect(render('{submitters[1].first_name}', submitter, email: true)).to eq('Ada')
      expect(render('Hi there,', submitter, email: true)).to eq('Hi there,')
    end
  end
end
