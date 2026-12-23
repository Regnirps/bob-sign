# frozen_string_literal: true

RSpec.describe Templates::CreateAttachments do
  let(:pdf_data) { Rails.root.join('spec/fixtures/sample-document.pdf').binread }
  let(:image_data) { Rails.root.join('spec/fixtures/sample-image.png').binread }

  def build_zip(entries)
    Zip::OutputStream.write_buffer do |zip|
      entries.each do |name, data|
        zip.put_next_entry(name)
        zip.write(data) if data
      end
    end.string
  end

  def zip_upload(data, type: described_class::ZIP_CONTENT_TYPE)
    tempfile = Tempfile.new(['upload', '.zip'])
    tempfile.binmode
    tempfile.write(data)
    tempfile.rewind

    ActionDispatch::Http::UploadedFile.new(filename: 'upload.zip', type:, tempfile:)
  end

  describe '.extract_zip_files' do
    it 'extracts supported files byte for byte and skips the rest' do
      data = build_zip('docs/' => nil, 'docs/contract.pdf' => pdf_data, 'photo.png' => image_data, 'notes.txt' => 'hi')

      files = described_class.extract_zip_files([zip_upload(data)])

      expect(files.map(&:original_filename)).to eq(%w[contract.pdf photo.png])
      expect(files.map(&:content_type)).to eq(%w[application/pdf image/png])
      expect(files.map(&:read)).to eq([pdf_data, image_data])
    end

    it 'accepts the x-zip-compressed content type' do
      upload = zip_upload(build_zip('contract.pdf' => pdf_data), type: described_class::X_ZIP_CONTENT_TYPE)

      expect(described_class.extract_zip_files(upload).map(&:original_filename)).to eq(['contract.pdf'])
    end

    it 'passes files that are not zips through unchanged' do
      upload = ActionDispatch::Http::UploadedFile.new(
        filename: 'contract.pdf', type: 'application/pdf', tempfile: StringIO.new(pdf_data)
      )

      expect(described_class.extract_zip_files([upload])).to eq([upload])
    end

    it 'caps the extracted size at 100 MB' do
      expect(described_class::MAX_ZIP_SIZE).to eq(100.megabytes)
    end

    it 'accepts files that add up to exactly the size cap' do
      stub_const("#{described_class}::MAX_ZIP_SIZE", pdf_data.bytesize + image_data.bytesize)

      data = build_zip('contract.pdf' => pdf_data, 'photo.png' => image_data)

      expect(described_class.extract_zip_files([zip_upload(data)]).map(&:read)).to eq([pdf_data, image_data])
    end

    it 'rejects files that add up to one byte over the size cap' do
      stub_const("#{described_class}::MAX_ZIP_SIZE", pdf_data.bytesize + image_data.bytesize - 1)

      data = build_zip('contract.pdf' => pdf_data, 'photo.png' => image_data)

      expect { described_class.extract_zip_files([zip_upload(data)]) }
        .to raise_error(described_class::InvalidFileType, 'zip_too_large')
    end

    it 'rejects a small zip that inflates past the size cap' do
      stub_const("#{described_class}::MAX_ZIP_SIZE", 100.kilobytes)

      data = build_zip('zeros.pdf' => "\0" * 1.megabyte)

      expect(data.bytesize).to be < 100.kilobytes
      expect { described_class.extract_zip_files([zip_upload(data)]) }
        .to raise_error(described_class::InvalidFileType, 'zip_too_large')
    end

    it 'rejects an entry that holds more data than it declares' do
      data = build_zip('zeros.pdf' => "\0" * 1.megabyte)
      declared_size = [1.megabyte].pack('V')

      expect(data.scan(declared_size).size).to eq(2)

      data = data.gsub(declared_size, [1.kilobyte].pack('V'))

      expect { described_class.extract_zip_files([zip_upload(data)]) }.to raise_error(Zip::EntrySizeError)
    end
  end

  describe '.call' do
    let(:account) { create(:account) }
    let(:template) { create(:template, account:, author: create(:user, account:), attachment_count: 0) }

    it 'creates a template document from a PDF in an uploaded zip' do
      upload = zip_upload(build_zip('docs/contract.pdf' => pdf_data))

      documents, = described_class.call(template, { files: [upload] })

      expect(documents.map { |document| document.filename.to_s }).to eq(['contract.pdf'])
      expect(documents.first.download).to eq(pdf_data)
      expect(template.documents.reload.map(&:id)).to include(documents.first.id)
    end
  end
end
