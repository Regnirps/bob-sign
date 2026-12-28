# frozen_string_literal: true

# BOB Pro: the `limit` in the address of a list page, which infinite scroll writes there, and its cap.
describe 'Pagination limit' do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }

  before do
    now = Time.current

    User.insert_all!(Array.new(200) do |i|
      { account_id: account.id, email: "person-#{i}@example.com", role: 'member', uuid: SecureRandom.uuid,
        encrypted_password: 'none', created_at: now, updated_at: now }
    end)

    sign_in(admin)
  end

  it 'honours the limit, caps it at 200, and logs no pagy deprecation' do
    { {} => 10, { limit: 25 } => 25, { limit: 201 } => 200 }.each do |params, shown|
      expect { get settings_users_path, params: }.not_to output(/\[PAGY\]/).to_stderr

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.css('tbody tr').size).to eq(shown)
      expect(response.body).to include("1-#{shown} of 201 users")
    end
  end
end
