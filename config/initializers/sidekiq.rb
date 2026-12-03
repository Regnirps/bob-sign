# frozen_string_literal: true

require 'sidekiq/web' if defined?(Puma)

if !ENV['SIDEKIQ_BASIC_AUTH_PASSWORD'].to_s.empty? && defined?(Sidekiq::Web)
  Sidekiq::Web.use(Rack::Auth::Basic) do |_, password|
    ActiveSupport::SecurityUtils.secure_compare(
      Digest::SHA256.hexdigest(password),
      Digest::SHA256.hexdigest(ENV.fetch('SIDEKIQ_BASIC_AUTH_PASSWORD'))
    )
  end
end

Sidekiq.strict_args!

Sidekiq.configure_server do |config|
  config.logger.formatter = Sidekiq::Logger::Formatters::JSON.new if ENV['LOG_FORMATTER'] == 'json'

  # BOB Pro (SEC-3): job-failure alert email, see lib/bob_job_alert.rb. Added once per
  # config; BobJobAlert is looked up only when a job fails, not while the app boots.
  unless config[:bob_job_alert_installed]
    config[:bob_job_alert_installed] = true
    config.death_handlers << ->(job, exception) { BobJobAlert.job_died(job, exception) }
    config.error_handlers << ->(exception, context, _config = nil) { BobJobAlert.job_failed(exception, context) }
  end
end
