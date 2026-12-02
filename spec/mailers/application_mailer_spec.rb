# frozen_string_literal: true

RSpec.describe ApplicationMailer do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, template:) }
  let(:submitter) do
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], account:, email: 'signer@example.com')
  end

  it 'signs the signer invitation email footer as BOB Pro' do
    mail = SubmitterMailer.invitation_email(submitter)
    body = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

    expect(body).to include("Sent using <a href=\"#{BobBrand::URL}\">#{BobBrand::NAME}</a>.")
    expect(body).not_to include('DocuSeal')
  end

  it 'names BOB Pro in the team invitation email subject and body' do
    invited = create(:user, account:)
    mail = UserMailer.invitation_email(invited)
    body = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

    expect(mail.subject).to eq("You are invited to #{BobBrand::NAME}")
    expect(body).to include(BobBrand::NAME)
    expect(body).not_to include('DocuSeal')
  end

  it 'uses BOB Pro as the default sender name' do
    expect(Mail::Address.new(ApplicationMailer.default[:from]).display_name).to eq(BobBrand::NAME)
  end
end
