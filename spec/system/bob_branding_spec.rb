# frozen_string_literal: true

RSpec.describe 'BOB Pro branding' do
  let(:account) { create(:account) }
  let!(:user) { create(:user, account:, email: 'brand.check@example.com', password: 'strong_password') }

  def expect_bob_logo
    expect(page).to have_css("img[src='#{BobBrand::LOGO_PATH}'][alt='#{BobBrand::NAME}']")
    expect(page).to have_no_css('svg[style*="#e97a42"]')
  end

  # The one small footer line: DocuSeal's logo, "Powered by DocuSeal" and "Source code".
  def expect_docuseal_credit_and_source_link
    line = first('.bob-attribution')

    expect(line[:style]).to include('font-size: 12px')
    expect(line).to have_css("img[src='#{BobBrand::UPSTREAM_LOGO_PATH}']")
    expect(line).to have_content('Powered by DocuSeal')
    expect(line).to have_link('DocuSeal', href: %r{\Ahttps://www\.docuseal\.com})
    expect(line).to have_link('Source code', href: BobBrand::SOURCE_CODE_URL)
    expect(page).to have_no_content('DocuSign')
  end

  it 'shows the BOB Pro logo, name and attribution on the sign-in page' do
    visit new_user_session_path

    expect(page).to have_title(BobBrand::NAME)
    expect(page.title).not_to include('DocuSeal')
    expect_bob_logo
    expect_docuseal_credit_and_source_link
    expect(page).to have_css("link[rel='icon'][href='/favicon.svg?v=#{BobBrand::ICON_VERSION}']", visible: :all)

    icon_hrefs = all("link[rel='icon'], link[rel='apple-touch-icon']", visible: :all).pluck(:href)

    expect(icon_hrefs.size).to eq(5)
    expect(icon_hrefs).to all(end_with("?v=#{BobBrand::ICON_VERSION}"))
  end

  it 'shows the BOB Pro logo, name and attribution on the dashboard' do
    sign_in(user)
    visit root_path

    expect(page).to have_title(BobBrand::NAME)
    expect(page.title).not_to include('DocuSeal')
    expect_bob_logo
    within('#app_attribution') { expect_docuseal_credit_and_source_link }
  end

  it 'shows the BOB Pro landing page instead of the DocuSeal one when signed out' do
    visit root_path

    expect_bob_logo
    expect(page).to have_content("#{BobBrand::NAME} document signing")
    expect(page).to have_no_content('A self-hosted and open-source web platform')
    expect_docuseal_credit_and_source_link
  end

  it 'keeps the DocuSeal credit and source code link in the full-screen template builder' do
    template = create(:template, account:, author: user, except_field_types: %w[phone payment])

    sign_in(user)
    visit edit_template_path(template)

    expect_bob_logo
    within('#builder_attribution') { expect_docuseal_credit_and_source_link }
  end

  it 'keeps the DocuSeal credit and source code link in the template preview' do
    template = create(:template, account:, author: user)

    sign_in(user)
    visit template_preview_path(template)

    expect_bob_logo
    within('#builder_attribution') { expect_docuseal_credit_and_source_link }
  end

  it 'keeps the DocuSeal credit and source code link on the signed-in submission page' do
    template = create(:template, account:, author: user)
    submission = create(:submission, :with_submitters, template:, created_by_user: user)

    sign_in(user)
    visit submission_path(submission)

    expect_bob_logo
    within('#submission_attribution') { expect_docuseal_credit_and_source_link }
  end

  it 'keeps the Open button clear of the credit on a short upload screen' do
    sign_in(user)
    page.current_window.resize_to(640, 320)
    visit "/new?#{{ url: 'https://example.com/contract.pdf', filename: 'contract.pdf' }.to_query}"

    expect(page).to have_button('Open')
    within('#upload_attribution') { expect_docuseal_credit_and_source_link }

    open_button_clear = page.evaluate_script(<<~JS)
      (() => {
        const buttons = Array.from(document.querySelectorAll('confirm-upload button'));
        const button = buttons.find((b) => b.textContent.includes('Open'));
        button.scrollIntoView({ block: 'center' });
        const rect = button.getBoundingClientRect();
        const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2);
        const footer = document.getElementById('upload_attribution').getBoundingClientRect();
        return button.contains(hit) && footer.top >= rect.bottom;
      })()
    JS

    expect(open_button_clear).to be(true)
  ensure
    page.current_window.resize_to(1200, 800)
  end

  it 'shows no DocuSeal upsell, console or help box on the settings pages' do
    sign_in(user)
    visit settings_account_path

    expect(page).to have_no_link('Upgrade', visible: :all)
    expect(page).to have_no_link('Console', visible: :all)
    expect(page).to have_no_link('Plans', visible: :all)
    expect(page).to have_no_link('Ask AI', visible: :all)
    expect(page).to have_no_css('#support_channels', visible: :all)
    expect(page).to have_no_content('DocuSeal Pro')

    docuseal_links = all('a[href*="docuseal"]', visible: :all)

    expect(docuseal_links.map { |link| link.matches_css?('.bob-attribution a') }).to all(be(true))
    expect(page.text.sub(find('#app_attribution').text, '')).not_to include('DocuSeal')
    within('#app_attribution') { expect_docuseal_credit_and_source_link }
  end

  it 'marks the trusted signature row as not available instead of linking to DocuSeal Pro' do
    sign_in(user)
    visit settings_esign_path

    expect(page).to have_content('DocuSeal Trusted Signature')
    expect(page).to have_content('Not available')
    expect(page).to have_no_link('Unlock with DocuSeal Pro', visible: :all)
    expect(page).to have_no_css('a[href*="console.docuseal"], a[href*="docuseal.com/sign_up"]', visible: :all)
  end

  context 'when the signer must pass email verification first' do
    let(:template) { create(:template, account:, author: user, only_field_types: %w[text]) }
    let(:submission) { create(:submission, template:) }
    let(:submitter) do
      create(:submitter, submission:, uuid: template.submitters.first['uuid'], account:, email: 'signer@example.com')
    end

    before do
      template.update(preferences: { require_email_2fa: true })
    end

    it 'shows the BOB Pro logo, the DocuSeal credit and the source code link on the code page' do
      visit submit_form_path(slug: submitter.slug)

      expect(page).to have_button('Send verification code')
      expect_bob_logo
      expect_docuseal_credit_and_source_link
    end
  end

  context 'when a signer opens the signing page' do
    let(:template) { create(:template, account:, author: user, except_field_types: %w[phone payment stamp]) }
    let(:submission) { create(:submission, template:) }
    let(:submitter) do
      create(:submitter, submission:, uuid: template.submitters.first['uuid'], account:, email: 'signer@example.com')
    end

    it 'shows the BOB Pro logo, the DocuSeal credit and the source code link' do
      visit submit_form_path(slug: submitter.slug)

      expect(page).to have_title("| #{BobBrand::NAME}")
      expect(page.title).not_to include('DocuSeal')
      expect_bob_logo
      expect_docuseal_credit_and_source_link
    end
  end
end
