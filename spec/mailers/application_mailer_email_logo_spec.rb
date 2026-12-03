# frozen_string_literal: true

# BRAND-2: the BOB Pro logo at the top of every HTML email.
RSpec.describe ApplicationMailer do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, template:, created_by_user: user) }
  let(:submitter) do
    create(:submitter, submission:, uuid: template.submitters.first['uuid'], account:, email: 'signer@example.com')
  end

  let(:app_host) { 'sign.example.com' }
  let(:url_options) { { host: app_host, port: nil, protocol: 'https' } }
  let(:env) { ENV.to_h.except('EMAIL_HOST') }

  before do
    allow(Docuseal).to receive(:default_url_options).and_return(url_options)
    stub_const('ENV', env)
  end

  def html_of(mail)
    mail.html_part ? mail.html_part.body.to_s : mail.body.to_s
  end

  def logo_imgs(html_or_doc)
    doc = html_or_doc.is_a?(String) ? Nokogiri::HTML(html_or_doc) : html_or_doc

    doc.css(%(img[src$="#{BobBrand::EMAIL_LOGO_PATH}"]))
  end

  def text_of(mail)
    HtmlToPlainTextInterceptor.process(mail.message).text_part.decoded
  end

  def expect_logo_header(mail, host: app_host)
    html = html_of(mail)
    doc = Nokogiri::HTML(html)
    imgs = logo_imgs(doc)

    expect(imgs.size).to eq(1)

    img = imgs.first

    expect(img['src']).to eq("https://#{host}/bob-logo-email.png")
    expect(img['alt']).to eq('BOB Pro')
    expect(img['width']).to eq('120')
    expect(img['style']).to include('width: 120px', 'height: auto')
    expect(img.ancestors('div').first['style']).to include('text-align: left')

    first_element = doc.at('body').element_children.first

    expect(first_element.at('img')).to eq(img)
    expect(html).to include('Powered by')
    expect(html).to include(%(<a href="#{BobBrand::UPSTREAM_URL}" style="color: #{BobBrand::MUTED_COLOR}">DocuSeal</a>))
  end

  def expect_no_logo_header(mail)
    html = html_of(mail)

    expect(logo_imgs(html)).to be_empty
    expect(html).not_to include('bob-logo-email')
    expect(html).to include('Powered by')
  end

  describe 'every HTML email starts with the logo' do
    it 'signer invitation' do
      expect_logo_header(SubmitterMailer.invitation_email(submitter))
    end

    it 'signer invitation to view' do
      expect_logo_header(SubmitterMailer.invitation_view_email(submitter))
    end

    it 'completed notification' do
      template.update!(preferences: { 'completed_notification_email_attach_documents' => false,
                                      'completed_notification_email_attach_audit' => false })

      expect_logo_header(SubmitterMailer.completed_email(submitter, user))
    end

    it 'declined notification' do
      create(:submission_event, submission:, submitter:, event_type: 'decline_form', data: { 'reason' => 'Wrong date' })

      expect_logo_header(SubmitterMailer.declined_email(submitter, user))
    end

    it 'documents copy' do
      template.update!(preferences: { 'documents_copy_email_attach_documents' => false,
                                      'documents_copy_email_attach_audit' => false })

      expect_logo_header(SubmitterMailer.documents_copy_email(submitter))
    end

    it 'signer verification code' do
      expect_logo_header(SubmitterMailer.otp_verification_email(submitter))
    end

    it 'template verification code' do
      expect_logo_header(TemplateMailer.otp_verification_email(template, email: 'signer@example.com'))
    end

    it 'team invitation' do
      expect_logo_header(UserMailer.invitation_email(create(:user, account:)))
    end

    it 'password reset' do
      token = user.send(:set_reset_password_token)

      expect_logo_header(Devise::Mailer.reset_password_instructions(user, token))
    end

    it 'SMTP setup confirmation' do
      expect_logo_header(SettingsMailer.smtp_successful_setup('admin@example.com'))
    end
  end

  describe 'host' do
    it 'uses the same host as the links in the email' do
      html = html_of(SubmitterMailer.invitation_email(submitter))
      link = Nokogiri::HTML(html).css('a').find { |a| a['href'].to_s.include?("/s/#{submitter.slug}") }

      expect(URI.parse(link['href']).host).to eq(app_host)
      expect(URI.parse(logo_imgs(html).first['src']).host).to eq(app_host)
    end

    context 'when EMAIL_HOST is set' do
      let(:env) { ENV.to_h.merge('EMAIL_HOST' => 'mail.example.com') }

      it 'uses EMAIL_HOST, like the links' do
        html = html_of(SubmitterMailer.invitation_email(submitter))
        link = Nokogiri::HTML(html).css('a').find { |a| a['href'].to_s.include?("/s/#{submitter.slug}") }

        expect(URI.parse(link['href']).host).to eq('mail.example.com')
        expect_logo_header(SubmitterMailer.invitation_email(submitter), host: 'mail.example.com')
      end
    end

    context 'when the app runs on https with a non-default port' do
      let(:url_options) { { host: app_host, port: 8443, protocol: 'https' } }

      it 'keeps the port' do
        src = logo_imgs(html_of(SettingsMailer.smtp_successful_setup('admin@example.com'))).first['src']

        expect(src).to eq("https://#{app_host}:8443/bob-logo-email.png")
      end
    end

    context 'when the app is configured with http' do
      let(:url_options) { { host: app_host, port: 3000, protocol: 'http' } }

      it 'still uses an absolute https URL on that host' do
        src = logo_imgs(html_of(SettingsMailer.smtp_successful_setup('admin@example.com'))).first['src']

        expect(src).to eq("https://#{app_host}/bob-logo-email.png")
      end
    end
  end

  describe 'when no host is configured' do
    let(:url_options) { { host: nil, port: nil, protocol: 'https' } }

    it 'leaves the header out of the SMTP setup confirmation' do
      expect_no_logo_header(SettingsMailer.smtp_successful_setup('admin@example.com'))
    end

    it 'leaves the header out of the signer verification code' do
      expect_no_logo_header(SubmitterMailer.otp_verification_email(submitter))
    end

    it 'leaves the header out of the template verification code' do
      expect_no_logo_header(TemplateMailer.otp_verification_email(template, email: 'signer@example.com'))
    end

    context 'when EMAIL_HOST is blank' do
      let(:url_options) { { host: app_host, port: nil, protocol: 'https' } }
      let(:env) { ENV.to_h.merge('EMAIL_HOST' => '') }

      it 'leaves the header out' do
        expect_no_logo_header(SettingsMailer.smtp_successful_setup('admin@example.com'))
      end
    end
  end

  describe 'plain-text part' do
    it 'is the same with and without the logo header' do
      with_logo = text_of(SettingsMailer.smtp_successful_setup('admin@example.com'))

      allow(Docuseal).to receive(:default_url_options).and_return({ host: nil, port: nil, protocol: 'https' })

      without_logo = text_of(SettingsMailer.smtp_successful_setup('admin@example.com'))

      expect(with_logo).to eq(without_logo)
      expect(with_logo).not_to include('bob-logo-email')
    end

    it 'does not mention the logo in the signer invitation' do
      text = text_of(SubmitterMailer.invitation_email(submitter))

      expect(text).not_to include('bob-logo-email')
      expect(text.lines.first.strip).not_to eq('BOB Pro')
    end
  end
end
