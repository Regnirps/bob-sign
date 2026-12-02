const path = require('path')

module.exports = {
  future: {
    hoverOnlyWhenSupported: true
  },
  content: [
    path.resolve(__dirname, 'app/javascript/template_builder/dynamic_area.vue'),
    path.resolve(__dirname, 'app/javascript/template_builder/dynamic_section.vue')
  ],
  theme: {
    extend: {
      colors: {
        'base-100': '#fbfaf7',
        'base-200': '#f3f1ec',
        'base-300': '#d6d4cf',
        'base-content': '#0b0b0c'
      }
    }
  }
}
