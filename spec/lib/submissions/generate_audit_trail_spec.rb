# frozen_string_literal: true

# BRAND-3: the audit log has no "Verify" link, explains its hashes and shows when
# each signer signed. Hashes, events, the PDF signature and its reason are unchanged.
RSpec.describe Submissions::GenerateAuditTrail do
  let(:timezone) { 'Eastern Time (US & Canada)' }
  let(:account) { create(:account, timezone:) }
  let(:user) { create(:user, account:) }
  let(:template) do
    create(:template, account:, author: user, submitter_count: 2, only_field_types: %w[text])
  end
  let(:submission) { create(:submission, template:, created_by_user: user) }
  let(:signed_at) { Time.utc(2026, 11, 30, 15, 4, 5) }
  let(:signer) do
    create(:submitter, submission:, uuid: template.submitters.first['uuid'],
                       name: 'Ada Lovelace', email: 'ada@example.com', completed_at: signed_at)
  end
  let(:waiting) do
    create(:submitter, submission:, uuid: template.submitters.second['uuid'],
                       name: 'Grace Hopper', email: 'grace@example.com')
  end

  before do
    create(:encrypted_config, key: EncryptedConfig::ESIGN_CERTS_KEY,
                              value: GenerateCertificate.call.transform_values(&:to_pem))

    create(:submission_event, submission:, submitter: signer, event_type: 'view_form',
                              event_timestamp: signed_at - 10.minutes)
    create(:submission_event, submission:, submitter: signer, event_type: 'complete_form',
                              event_timestamp: signed_at)
    create(:submission_event, submission:, submitter: waiting, event_type: 'view_form',
                              event_timestamp: signed_at + 1.hour)

    # Uploaded documents carry a SHA256 (Templates::CreateAttachments); the template factory skips it.
    template.documents.each do |document|
      sha256 = Base64.urlsafe_encode64(Digest::SHA256.digest(document.download))
      document.blob.update!(metadata: document.blob.metadata.merge('sha256' => sha256))
    end

    Submissions::GenerateResultAttachments.call(signer)
  end

  def build_pdf
    io = StringIO.new
    described_class.build_audit_trail(submission.reload).write(io)

    io.string
  end

  def text_of(pdf)
    Pdfium::Document.open_io(StringIO.new(pdf)) do |doc|
      Array.new(doc.page_count) { |i| doc.get_page(i).text }.join("\n")
    end.gsub(/\s+/, ' ')
  end

  def link_uris(pdf)
    HexaPDF::Document.new(io: StringIO.new(pdf)).pages.flat_map do |page|
      Array(page[:Annots]).filter_map { |annot| annot[:A] && annot[:A][:URI] }
    end
  end

  def event_log_time(time, format: :long)
    "#{I18n.l(time.in_time_zone(timezone), format:)} #{TimeUtils.timezone_abbr(timezone, time)}"
  end

  describe 'Verify link' do
    it 'is gone, along with any link to the settings page' do
      pdf = build_pdf

      expect(text_of(pdf)).not_to include(I18n.t('verify'))
      expect(link_uris(pdf).join(' ')).not_to include('settings/esign')
      expect(described_class).not_to respond_to(:show_verify?)
    end
  end

  describe 'hashes' do
    it 'shows the same SHA256 values as before, with one note that explains them' do
      text = text_of(build_pdf)
      result = signer.documents.reload.first
      original = submission.schema_documents.first

      expect(text).to include(I18n.t('original_sha256'), I18n.t('result_sha256'))
      expect(text).to include(original.metadata['sha256'])
      expect(text).to include(result.metadata['sha256'])
      expect(result.metadata['sha256']).to match(/\A[A-Za-z0-9_-]{43}=\z/)
      expect(text.scan('SHA256 fingerprints').size).to eq(1)
      expect(text).to include('Original: the document before signing')
      expect(text).to include('it should match Result')
    end

    it 'points at the signed document listed beside the value, since emailed copies can be renamed' do
      text = text_of(build_pdf)

      expect(text).to include('Result: the signed document listed beside it (the emailed copy may have a ' \
                              'different file name).')
      expect(text).not_to include('named beside it')
    end

    context 'when the account combines completed documents and the audit log' do
      let(:combined_note) do
        'Result values are for the individual signed documents. When they are sent as one combined PDF, ' \
          'that file is signed separately, so its SHA256 matches no Result value.'
      end

      before do
        create(:account_config, account:, key: AccountConfig::COMBINE_PDF_RESULT_KEY, value: true)
      end

      it 'replaces the fingerprint note with one saying the values are for the individual documents' do
        text = text_of(build_pdf)

        expect(I18n.t('bob_audit_log_combined_note')).to eq(combined_note)
        expect(text).to include(combined_note)
        expect(text).not_to include('SHA256 fingerprints')
        expect(text).not_to include('it should match Result')
        expect(text).to include(signer.documents.reload.first.metadata['sha256'])
      end

      it 'prints the same note, true for any copy, in the stored standalone audit log' do
        waiting.update!(completed_at: signed_at + 2.hours)
        create(:submission_event, submission:, submitter: waiting, event_type: 'complete_form',
                                  event_timestamp: signed_at + 2.hours)
        # The log lists the last signer's documents, as ProcessSubmitterCompletionJob makes them first.
        Submissions::GenerateResultAttachments.call(waiting.reload)

        attachment = described_class.call(submission.reload)
        text = text_of(attachment.download)

        expect(attachment.name).to eq('audit_trail')
        expect(text).to include(waiting.documents.reload.first.metadata['sha256'])
        expect(text).to include(combined_note)
        expect(text).not_to include('SHA256 fingerprints')
        expect(text).not_to include('this combined file')
      end

      it 'keeps the fingerprint note when the template has a verification field, so documents stay separate' do
        verification_field = { 'uuid' => SecureRandom.uuid, 'type' => 'verification', 'name' => 'Verify ID',
                               'submitter_uuid' => signer.uuid, 'areas' => [] }
        submission.update!(template_fields: submission.template_fields + [verification_field])

        text = text_of(build_pdf)

        expect(text.scan('SHA256 fingerprints').size).to eq(1)
        expect(text).not_to include(combined_note)
      end
    end

    context 'when the account does not combine documents' do
      it 'shows the fingerprint note and not the combined note, also with the setting saved as off' do
        create(:account_config, account:, key: AccountConfig::COMBINE_PDF_RESULT_KEY, value: false)

        text = text_of(build_pdf)

        expect(text.scan('SHA256 fingerprints').size).to eq(1)
        expect(text).not_to include('sent as one combined PDF')
      end
    end

    it 'describes the values accurately: base64url of the SHA256 of the signed file' do
      result = signer.documents.reload.first

      expect(result.metadata['sha256']).to eq(Base64.urlsafe_encode64(Digest::SHA256.digest(result.download)))
      expect(I18n.t('bob_audit_log_sha256_note')).to include('SHA256', 'base64url')
    end

    it 'leaves the note out when an original is the storage checksum rather than a SHA256' do
      original = template.documents.first
      original.blob.update!(metadata: original.blob.metadata.except('sha256'))

      text = text_of(build_pdf)

      expect(text).to include(original.checksum)
      expect(text).not_to include('SHA256 fingerprints')
    end

    it 'leaves the note out when a result is the storage checksum rather than a SHA256' do
      result = signer.documents.reload.first
      result.blob.update!(metadata: result.blob.metadata.except('sha256'))

      text = text_of(build_pdf)

      expect(text).to include(result.checksum)
      expect(text).not_to include('SHA256 fingerprints')
    end
  end

  describe 'Signed line' do
    it 'shows the signing time in the same format and zone as the event log, only for signers who completed' do
      text = text_of(build_pdf)
      signed_time = event_log_time(signed_at)

      expect(signed_time).to match(/E[SD]T\z/)
      expect(text).to include("#{I18n.t('signed')}: #{signed_time}")
      expect(text.scan(signed_time).size).to eq(2)
      expect(text.scan("#{I18n.t('signed')}: ").size).to eq(1)
      expect(text).to include('Grace Hopper')
    end

    it 'follows the event log when the account shows seconds' do
      create(:account_config, account:, key: AccountConfig::WITH_TIMESTAMP_SECONDS_KEY, value: true)

      text = text_of(build_pdf)
      signed_time = event_log_time(signed_at, format: :detailed)

      expect(text).to include("#{I18n.t('signed')}: #{signed_time}")
      expect(text.scan(signed_time).size).to eq(2)
    end

    it 'is left out when a signer is marked completed with no completion event, as from the API' do
      SubmissionEvent.where(submitter_id: signer.id, event_type: 'complete_form').delete_all

      pdf = nil

      expect { pdf = build_pdf }.not_to raise_error
      expect(signer.reload.completed_at).to be_present
      expect(text_of(pdf)).to include('Ada Lovelace')
      expect(text_of(pdf)).not_to include("#{I18n.t('signed')}: ")
    end

    it 'is left out for a viewer, who does not sign' do
      template_submitters = submission.template_submitters.deep_dup
      template_submitters.first['is_viewer'] = true
      submission.update!(template_submitters:)

      expect(text_of(build_pdf)).not_to include("#{I18n.t('signed')}: ")
    end
  end

  describe 'event log and signature' do
    it 'keeps every event row' do
      text = text_of(build_pdf)

      expect(text).to include(event_log_time(signed_at - 10.minutes))
      expect(text).to include(event_log_time(signed_at + 1.hour))
    end

    it 'still signs the audit log with the same reason' do
      expect(described_class.sign_reason).to eq('Signed with DocuSeal.com')

      waiting.update!(completed_at: signed_at + 2.hours)
      create(:submission_event, submission:, submitter: waiting, event_type: 'complete_form',
                                event_timestamp: signed_at + 2.hours)

      attachment = described_class.call(submission.reload)
      pdf = HexaPDF::Document.new(io: StringIO.new(attachment.download))
      signature = pdf.signatures.to_a.first

      expect(attachment.name).to eq('audit_trail')
      expect(signature).to be_present
      expect(signature[:Reason]).to eq('Signed with DocuSeal.com')
      expect(text_of(attachment.download).scan("#{I18n.t('signed')}: ").size).to eq(2)
    end
  end
end
