# frozen_string_literal: true

# BRAND-3: a horizontal rule in an HTML email becomes a --- divider in the plain-text part.
RSpec.describe HtmlToPlainText do
  it 'turns a horizontal rule into ---' do
    html = '<p>Thanks,<br>BOB Pro</p><hr style="border: 0; border-top: 1px solid #e5e3de;"><p>Footer</p>'

    expect(described_class.call(html)).to eq("Thanks,\nBOB Pro\n\n---\n\nFooter")
  end

  it 'gives the same text as the old paragraph divider' do
    old_html = "<p>Body</p>\n<p>\n  ---\n</p>\n<p>Footer</p>"
    new_html = "<p>Body</p>\n<hr>\n<p>Footer</p>"

    expect(described_class.call(new_html)).to eq(described_class.call(old_html))
  end

  it 'leaves text without a rule unchanged' do
    expect(described_class.call('<p>Hi there,</p><p>Sign here</p>')).to eq("Hi there,\n\nSign here")
  end
end
