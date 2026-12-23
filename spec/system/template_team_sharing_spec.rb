# frozen_string_literal: true

RSpec.describe 'Shared with the team' do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }
  let(:template) do
    create(:template, account:, author: admin, preferences: { 'bcc_completed' => 'outside@example.org' })
  end

  before do
    sign_in(admin)
    visit template_path(template)
    find("a[href='#{template_preferences_path(template)}']", match: :first).click
  end

  it 'asks about the hidden-copy address, then shares the template' do
    find_by_id('template_shared_with_team').click

    expect(page).to have_content('outside@example.org')
    click_button 'Clear and share'

    expect(page).to have_content('Changes have been saved')
    expect(template.reload).to be_shared_with_team
    expect(template.preferences).not_to have_key('bcc_completed')
  end
end
