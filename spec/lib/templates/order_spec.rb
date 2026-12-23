# frozen_string_literal: true

# BOB Pro: "last used" follows what this person can see, or the order would tell when someone else sent a document.
# Folders are ordered with the same rule.
describe Templates::Order do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }
  let(:member) { create(:user, :member, account:) }

  def build_template(updated_at, **)
    create(:template, account:, author: admin, only_field_types: %w[text], **)
      .tap { |template| template.update_columns(updated_at:) }
  end

  it "does not move a template up because of someone else's document" do
    older = build_template(3.days.ago, shared_with_team: true)
    newer = build_template(2.days.ago, shared_with_team: true)
    create(:submission, template: older, created_by_user: admin, created_at: 1.day.ago)
    order = ->(person) { described_class.call(Template.where(id: [older, newer]), person, 'used_at').to_a }

    expect(order.call(member)).to eq([newer, older])
    expect(order.call(admin)).to eq([older, newer])

    create(:submission, template: older, created_by_user: member, created_at: 1.day.ago)
    expect(order.call(member)).to eq([older, newer])
  end

  it 'does not move a folder up because of a template they cannot read' do
    older, newer = create_list(:template_folder, 2, account:, author: admin)
    build_template(3.days.ago, folder: older, shared_with_team: true)
    build_template(1.day.ago, folder: older)
    build_template(2.days.ago, folder: newer, shared_with_team: true)
    order = ->(person) { TemplateFolders.sort(TemplateFolder.where(id: [older, newer]), person, 'used_at').to_a }

    expect(order.call(member)).to eq([newer, older])
    expect(order.call(admin)).to eq([older, newer])
  end
end
