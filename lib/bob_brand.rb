# frozen_string_literal: true

# BOB Pro branding for this fork of DocuSeal (https://github.com/Regnirps/bob-sign).
# Only names, links and colours shown to people live here. The DocuSeal module keeps
# its own values because certificates, PDF metadata and two-factor setup read them.
module BobBrand
  NAME = 'BOB Pro'
  URL = 'https://bob.pro'
  # Repository root; its default branch, bob/main, holds the code that runs.
  SOURCE_CODE_URL = 'https://github.com/Regnirps/bob-sign'
  LOGO_PATH = '/bob-logo.svg'
  LOGO_WIDTH = 250.03
  LOGO_HEIGHT = 99.9
  # Email clients such as Gmail do not show SVG, so emails use this PNG (501x201).
  EMAIL_LOGO_PATH = '/bob-logo-email.png'
  EMAIL_LOGO_WIDTH = 120
  # Bump whenever the icon files in public/ change, so browsers refetch them despite the long cache headers.
  ICON_VERSION = '2'

  # DocuSeal's additional terms (Section 7(b) of the AGPL) require keeping the
  # original DocuSeal attribution in interactive user interfaces.
  UPSTREAM_NAME = 'DocuSeal'
  UPSTREAM_URL = 'https://www.docuseal.com'
  UPSTREAM_LOGO_PATH = '/logo.svg' # DocuSeal's own logo file, unchanged

  MUTED_COLOR = '#56544f'

  THEME_COLOR = '#fbfaf7'
end
