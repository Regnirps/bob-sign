# frozen_string_literal: true

RSpec.describe 'Template Builder' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:template) { create(:template, account:, author:, attachment_count: 3, except_field_types: %w[phone payment]) }

  before do
    sign_in(author)
  end

  context 'when manage template documents' do
    before do
      visit edit_template_path(template)
    end

    it 'replaces the document' do
      doc = find("div[id='documents_container'] div[data-document-uuid='#{template.schema[1]['attachment_uuid']}'")
      doc.click

      expect do
        doc.find('.replace-document-button').click
        doc.find('.replace-document-control input[type="file"]', visible: false)
           .attach_file(Rails.root.join('spec/fixtures/sample-image.png'))

        page.driver.wait_for_network_idle
      end.to change { template.documents.count }.by(1)

      expect(page).to have_content('sample-image')
    end
  end

  # BOB Pro: someone else can lose access to a template while it is open in their browser.
  context 'when the save is refused' do
    let(:author) { create(:user, :member, account:) }

    it 'says so, stays on the page and keeps the changes marked as unsaved' do
      visit edit_template_path(template)
      expect(page).to have_css('#save_button_container')
      expect(leaving_asks_first?).to be(false)

      template.update!(shared_with_team: true)

      accept_alert(/Your changes were not saved/) do
        find('#save_button_container').first('button, a').click
      end

      expect(page).to have_current_path(edit_template_path(template))
      expect(leaving_asks_first?).to be(true)
    end

    def leaving_asks_first?
      page.evaluate_script("!window.dispatchEvent(new Event('beforeunload', { cancelable: true }))")
    end
  end
end
