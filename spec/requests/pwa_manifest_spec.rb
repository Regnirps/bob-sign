# frozen_string_literal: true

describe 'PWA manifest' do
  describe 'GET /manifest.json' do
    it 'links both app icons with the icon version so browsers refetch them' do
      get '/manifest.json'

      expect(response).to have_http_status(:ok)

      icon_srcs = response.parsed_body['icons'].pluck('src')

      expect(icon_srcs).to eq(["/favicon.svg?v=#{BobBrand::ICON_VERSION}",
                               "/apple-touch-icon.png?v=#{BobBrand::ICON_VERSION}"])
    end
  end
end
