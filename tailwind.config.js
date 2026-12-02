module.exports = {
  future: {
    hoverOnlyWhenSupported: true
  },
  plugins: [
    require('daisyui')
  ],
  daisyui: {
    themes: [
      {
        docuseal: {
          'color-scheme': 'light',
          primary: '#e4e0e1',
          secondary: '#ef9fbc',
          accent: '#f23a16',
          neutral: '#0b0b0c',
          'base-100': '#fbfaf7',
          'base-200': '#f3f1ec',
          'base-300': '#d6d4cf',
          'base-content': '#0b0b0c',
          '--rounded-btn': '1.9rem',
          '--tab-border': '2px',
          '--tab-radius': '.5rem'
        }
      }
    ]
  }
}
