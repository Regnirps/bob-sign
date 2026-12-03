# frozen_string_literal: true

# BRAND-3: {submitter.first_name} falls back to "there" when the signer has no name.
RSpec.describe ReplaceEmailVariables do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, only_field_types: %w[text]) }
  let(:submission) { create(:submission, template:, created_by_user: user) }

  def submitter_named(name, email: 'signer@example.com')
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], name:, email:)
  end

  describe '{submitter.first_name}' do
    it 'reads "Hi there," when the signer has no name' do
      expect(described_class.call('Hi {submitter.first_name},', submitter: submitter_named(nil))).to eq('Hi there,')
    end

    it 'reads "Hi there," when the name is blank' do
      expect(described_class.call('Hi {submitter.first_name},', submitter: submitter_named(''))).to eq('Hi there,')
      expect(described_class.call('Hi {submitter.first_name},', submitter: submitter_named('   '))).to eq('Hi there,')
    end

    it 'uses the first name when there is one' do
      submitter = submitter_named('Ada Lovelace')

      expect(described_class.call('Hi {submitter.first_name},', submitter:)).to eq('Hi Ada,')
      expect(described_class.call('Hi {{submitter.first_name}},', submitter:)).to eq('Hi Ada,')
    end

    it 'falls back the same way in HTML' do
      expect(described_class.call('<p>Hi {submitter.first_name},</p>', submitter: submitter_named(nil),
                                                                         html_escape: true)).to eq('<p>Hi there,</p>')
    end

    it 'still escapes a real first name in HTML' do
      expect(described_class.call('Hi {submitter.first_name},', submitter: submitter_named('<b>Ada</b> L'),
                                                                 html_escape: true)).to eq('Hi &lt;b&gt;Ada&lt;/b&gt;,')
    end
  end

  describe 'other variables' do
    it 'are unchanged for a signer with no name' do
      submitter = submitter_named(nil)

      expect(described_class.call('{submitter.name}', submitter:)).to eq('signer@example.com')
      expect(described_class.call('[{submitter.email}]', submitter:)).to eq('[signer@example.com]')
      expect(described_class.call('[{submitters[1].first_name}]', submitter:)).to eq('[]')
      expect(described_class.call('[{submitters[1].name}]', submitter:)).to eq('[]')
    end

    it 'are unchanged for a signer with a name' do
      submitter = submitter_named('Ada Lovelace')

      expect(described_class.call('{submitter.name}', submitter:)).to eq('Ada Lovelace')
      expect(described_class.call('{submitters[1].first_name}', submitter:)).to eq('Ada')
      expect(described_class.call('Hi there,', submitter:)).to eq('Hi there,')
    end
  end
end
