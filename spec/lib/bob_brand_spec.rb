# frozen_string_literal: true

RSpec.describe BobBrand do
  it 'names the product BOB Pro and links the public source code' do
    expect(described_class::NAME).to eq('BOB Pro')
    expect(described_class::SOURCE_CODE_URL).to eq('https://github.com/bobProAI/bob-sign')
    expect(described_class::UPSTREAM_NAME).to eq('DocuSeal')
  end

  it 'ships the BOB logo, mark and derived icons' do
    %w[bob-logo.svg bob-bug.svg favicon.svg favicon.ico favicon-16x16.png favicon-32x32.png favicon-96x96.png
       apple-icon-180x180.png apple-touch-icon.png preview.png].each do |name|
      expect(Rails.public_path.join(name)).to exist
    end

    logo_svg = Rails.public_path.join(described_class::LOGO_PATH.delete_prefix('/')).read

    expect(logo_svg).to include('viewBox="0 0 250.03 99.9"')

    docuseal_logo = Rails.public_path.join(described_class::UPSTREAM_LOGO_PATH.delete_prefix('/')).read

    expect(docuseal_logo).to include('#e97a42')
  end

  it 'uses the BOB wordmark in the audit trail and signature stamp images' do
    logo = Vips::Image.new_from_buffer(PdfIcons.logo_data, '')
    stamp = Vips::Image.new_from_buffer(PdfIcons.stamp_logo_data, '')

    expect([logo.width, logo.height]).to eq([500, 200])
    expect([stamp.width, stamp.height]).to eq([506, 340])
  end

  it 'keeps the DocuSeal values that certificates, PDF metadata and two-factor setup read' do
    expect(Docuseal.product_name).to eq('DocuSeal')
    expect(Docuseal::PRODUCT_URL).to eq('https://www.docuseal.com')
  end
end
