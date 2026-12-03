# frozen_string_literal: true

# BRAND-3: the footer divider is a thin rule in HTML and stays --- in plain text.
RSpec.describe ApplicationMailer do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, template:, created_by_user: user) }
  let(:submitter) do
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], account:, email: 'signer@example.com')
  end

  let(:old_divider) { "<p>\n  ---\n</p>" }

  def html_of(mail)
    mail.html_part ? mail.html_part.body.to_s : mail.body.to_s
  end

  def text_of(mail)
    HtmlToPlainTextInterceptor.process(mail.message).text_part.decoded
  end

  def mails
    {
      invitation: SubmitterMailer.invitation_email(submitter),
      team_invitation: UserMailer.invitation_email(create(:user, account:)),
      smtp: SettingsMailer.smtp_successful_setup('admin@example.com')
    }
  end

  it 'draws a thin rule above the credit in the HTML part, with no --- left' do
    mails.each do |name, mail|
      doc = Nokogiri::HTML(html_of(mail))
      rules = doc.css('hr')

      expect(rules.size).to eq(1), name.to_s
      expect(rules.first['style']).to include('border: 0', 'border-top: 1px solid')
      expect(rules.first.next_element.text).to include(BobBrand::NAME, 'Powered by', 'DocuSeal')
      expect(doc.at('body').text).not_to include('---')
    end
  end

  it 'keeps the credit text and links unchanged' do
    html = html_of(SubmitterMailer.invitation_email(submitter))

    expect(html).to include(%(<a href="#{BobBrand::URL}" style="color: #{BobBrand::MUTED_COLOR}">#{BobBrand::NAME}</a>))
    expect(html).to include(%(<a href="#{BobBrand::UPSTREAM_URL}" style="color: #{BobBrand::MUTED_COLOR}">DocuSeal</a>))
    expect(html.scan('DocuSeal').size).to eq(1)
  end

  it 'keeps a --- divider right above the credit in the plain-text part' do
    lines = text_of(SubmitterMailer.invitation_email(submitter)).lines.map(&:strip)
    index = lines.index('---')

    expect(index).to be_present
    expect(lines[(index + 1)..].compact_blank.first).to start_with("#{BobBrand::NAME} ( #{BobBrand::URL} )")
    expect(lines.join("\n")).to include('Powered by', "DocuSeal ( #{BobBrand::UPSTREAM_URL} )")
  end

  it 'gives the same plain-text part as the old --- paragraph' do
    mails.each do |name, mail|
      html = html_of(mail)
      old_html = html.sub(/<hr [^>]*>/, old_divider)

      expect(old_html).not_to eq(html)
      expect(HtmlToPlainText.call(html)).to eq(HtmlToPlainText.call(old_html)), name.to_s
    end
  end
end
