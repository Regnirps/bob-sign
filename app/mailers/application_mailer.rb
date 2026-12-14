# frozen_string_literal: true

class ApplicationMailer < ActionMailer::Base
  default from: 'BOB Pro <info@docuseal.com>'
  layout 'mailer'

  register_interceptor ActionMailerConfigsInterceptor
  register_interceptor HtmlToPlainTextInterceptor
  register_preview_interceptor HtmlToPlainTextInterceptor

  register_observer ActionMailerEventsObserver

  before_action do
    ActiveStorage::Current.url_options = Docuseal.default_url_options
  end

  after_action :set_message_metadata
  after_action :set_message_uuid

  helper_method :bob_email_logo_url

  rescue_from StandardError do |e|
    raise e if e.message.match?(/\A\d+\z/)

    emailable_id, emailable_type = @message_metadata.to_h.values_at('record_id', 'record_type')

    account_id = EmailEvent.new(emailable_id:, emailable_type:).emailable&.account&.id

    raise e unless account_id

    raise e.exception("#{account_id} #{e.message}")
  end

  def default_url_options
    Docuseal.default_url_options.merge(host: ENV.fetch('EMAIL_HOST', Docuseal.default_url_options[:host]))
  end

  # Absolute https URL of the BOB Pro logo shown at the top of HTML emails, on the same
  # host the links in emails use. Nil when no host is configured, so the layout leaves
  # the header out instead of showing a broken image.
  def bob_email_logo_url
    options = default_url_options
    host = (@custom_domain.presence || options[:host]).to_s.strip

    return if host.blank?

    port = options[:port] if @custom_domain.blank? && options[:protocol].to_s == 'https'

    URI::HTTPS.build(host:, port:, path: BobBrand::EMAIL_LOGO_PATH).to_s
  rescue URI::InvalidComponentError
    nil
  end

  def set_message_metadata
    message.instance_variable_set(:@message_metadata, @message_metadata || {})
  end

  def set_message_uuid
    message['X-Message-Uuid'] = SecureRandom.uuid_v7
  end

  def assign_message_metadata(tag, record)
    @message_metadata = (@message_metadata || {}).merge(
      'tag' => tag,
      'record_id' => record.id,
      'record_type' => record.class.name
    )
  end

  def put_metadata(attrs)
    @message_metadata = (@message_metadata || {}).merge(attrs)
  end
end
