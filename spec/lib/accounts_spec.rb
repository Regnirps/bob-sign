# frozen_string_literal: true

describe Accounts do
  # BOB Pro: the copy starts like any other clone.
  it 'gives an account its default template private and with no hidden-copy address' do
    account = create(:user).account
    original = create(:template, account:, only_field_types: %w[text], shared_with_team: true,
                                 preferences: { bcc_completed: 'outside@example.org', submitters_order: 'random' })
    allow(Template).to receive(:find).with(1).and_return(original)

    copy = described_class.create_default_template(account)

    expect(copy.reload).to have_attributes(account_id: account.id, shared_with_team: false,
                                           preferences: { 'submitters_order' => 'random' })
  end
end
