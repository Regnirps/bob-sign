# frozen_string_literal: true

# BOB Pro branding for this fork of DocuSeal (https://github.com/bobProAI/bob-sign).
# Only names, links and colours shown to people live here. The DocuSeal module keeps
# its own values because certificates, PDF metadata and two-factor setup read them.
module BobBrand
  NAME = 'BOB Pro'
  URL = 'https://bob.pro'
  # Repository root; its default branch, bob/main, holds the code that runs.
  SOURCE_CODE_URL = 'https://github.com/bobProAI/bob-sign'
  LOGO_PATH = '/bob-logo.svg'
  LOGO_WIDTH = 250.03
  LOGO_HEIGHT = 99.9

  # DocuSeal's additional terms (Section 7(b) of the AGPL) require keeping the
  # original DocuSeal attribution in interactive user interfaces.
  UPSTREAM_NAME = 'DocuSeal'
  UPSTREAM_URL = 'https://www.docuseal.com'

  THEME_COLOR = '#fbfaf7'
end
