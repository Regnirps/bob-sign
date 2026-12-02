# frozen_string_literal: true

RSpec.describe ApplicationMailer do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, template:) }
  let(:submitter) do
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], account:, email: 'signer@example.com')
  end

  def expect_bob_footer_with_docuseal_credit(body)
    expect(body).to include(%(<a href="#{BobBrand::URL}" style="color: #{BobBrand::MUTED_COLOR}">#{BobBrand::NAME}</a>))
    expect(body).to include('Powered by')
    expect(body).to include(%(<a href="#{BobBrand::UPSTREAM_URL}" style="color: #{BobBrand::MUTED_COLOR}">DocuSeal</a>))
    expect(body).to include('font-size: 12px')
    expect(body.scan('DocuSeal').size).to eq(1)
    expect(body).not_to include('Sent using')
    expect(body).not_to include('DocuSign')
  end

  it 'ends the signer invitation email with the BOB Pro footer and one small DocuSeal credit' do
    mail = SubmitterMailer.invitation_email(submitter)
    body = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

    expect_bob_footer_with_docuseal_credit(body)
  end

  it 'names BOB Pro in the team invitation email subject and body' do
    invited = create(:user, account:)
    mail = UserMailer.invitation_email(invited)
    body = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

    expect(mail.subject).to eq("You are invited to #{BobBrand::NAME}")
    expect(body).to include(BobBrand::NAME)
    expect_bob_footer_with_docuseal_credit(body)
  end

  it 'uses BOB Pro as the default sender name' do
    expect(Mail::Address.new(described_class.default[:from]).display_name).to eq(BobBrand::NAME)
  end
end
