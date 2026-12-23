# frozen_string_literal: true

# BOB Pro: every controller, and why a Member can or cannot get in. A controller added by a DocuSeal update fails here
# until someone has checked that it refuses a Member another person's documents and templates, and added it to the list.
describe 'Controller access list' do
  # Asks the ability file about the record it loads, so a Member gets only what lib/abilities allows.
  let(:checks_the_record) do
    %w[
      Api::FormEvents Api::SubmissionDocuments Api::SubmissionEvents Api::Submissions Api::Submitters Api::Templates
      Api::TemplatesClone Mcp::CreateTemplate Mcp::LoadTemplate Mcp::SearchDocuments Mcp::SearchTemplates
      Mcp::SendDocuments Search StartFormSelf SubmissionDocumentsMetadata SubmissionEvents Submissions
      SubmissionsArchived SubmissionsDashboard SubmissionsDownload SubmissionsExport SubmissionsFilters
      SubmissionsUnarchive Submitters SubmittersAutocomplete SubmittersDownload SubmittersResubmit SubmittersSendEmail
      TemplateDocuments TemplateDocumentsCrop TemplateDocumentsMetadata TemplateDocumentsModify
      TemplateDocumentsPageObjects TemplateFolders TemplateFoldersAutocomplete Templates TemplatesArchived
      TemplatesArchivedSubmissions TemplatesClone TemplatesCloneAndReplace TemplatesCodeModal TemplatesDashboard
      TemplatesDebug TemplatesDetectFields TemplatesFolders TemplatesFormPreview TemplatesPreferences
      TemplatesPrefillableFields TemplatesPreview TemplatesRecipients TemplatesRestore TemplatesShareLink
      TemplatesShareLinkQr TemplatesShared TemplatesUploads TemplatesVersions
    ]
  end

  # Refuses a Member whatever they ask for. SubmissionsResendEmail asks for a permission no role has.
  let(:admin_only) do
    %w[
      AccountConfigs AccountCustomFields Accounts EmailSmtpSettings EsignSettings HiddenCopies NotificationsSettings
      PersonalizationSettings SearchEntriesReindex SmsSettings SsoSettings StorageSettings SubmissionsResendEmail
      TemplateSharingsTesting TemplatesTeamSharing TestingAccounts TestingApiSettings TimestampServer Users
      UsersSendResetPassword WebhookEvents WebhookHmac WebhookPreferences WebhookSecret WebhookSettings
    ]
  end

  # Only the signed-in person's own profile, settings and tokens.
  let(:own_profile) do
    %w[
      Api::Users ApiSettings EncryptedUserConfigs McpSettings MfaSetup Profile RevealAccessToken UserConfigs
      UserInitials UserSignatures
    ]
  end

  # A signer's own link, a public template link, or a signed link to one file. Open without signing in.
  let(:signer_links) do
    %w[
      Api::ActiveStorageBlobsProxy PreviewDocumentPage SendSubmissionEmail StartForm StartFormEmail2faSend
      StartFormResubmit SubmissionsDebug SubmissionsPreview SubmissionsPreviewDownload SubmitForm SubmitFormClickEmail
      SubmitFormCompletedDownload SubmitFormDecline SubmitFormDelegate SubmitFormDownload SubmitFormDrawSignature
      SubmitFormEmail2fas SubmitFormInvite SubmitFormMetadata SubmitFormPrefillAttachments SubmitFormUpload
      SubmitFormValues SubmitFormView
    ]
  end

  # Shows no document, template or account data, or is a base class or a dispatcher to one listed above.
  let(:no_records) do
    %w[
      Api::ApiBase Api::Tools Application ConsoleRedirect Dashboard EmbedScripts Errors Invitations Mcp Mcp::McpBase
      Mcp::Protocol Newsletters Passwords Pwa Sessions Settings Setup VerifyPdfSignature
    ]
  end

  it 'names every controller once' do
    controllers = Rails.root.glob('app/controllers/**/*_controller.rb').map do |path|
      path.relative_path_from(Rails.root.join('app/controllers')).to_s.delete_suffix('_controller.rb').camelize
    end

    expect([checks_the_record, admin_only, own_profile, signer_links, no_records].flatten)
      .to match_array(controllers)
  end
end
