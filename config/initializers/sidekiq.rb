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

  # BOB Pro (SEC-3): job-failure alert, see lib/bob_job_alert.rb. The handlers only take
  # the hour claim and queue a BobJobAlertJob (retry: false, queue bob_alerts in
  # config/sidekiq.yml), which sends the email; no SMTP work runs on the failing job's
  # thread. Added once per config; BobJobAlert is looked up only when a job fails, not
  # while the app boots. The embedded Sidekiq (lib/puma/plugin/sidekiq_embed.rb) runs this
  # block through Sidekiq.configure_embed.
  unless config[:bob_job_alert_installed]
    config[:bob_job_alert_installed] = true
    config.death_handlers << ->(job, exception) { BobJobAlert.job_died(job, exception) }
    config.error_handlers << ->(exception, context, _config = nil) { BobJobAlert.job_failed(exception, context) }
  end

  # BOB Pro (SIGN-BAK-1): the hourly check for the monthly copy, see lib/bob_backup.rb. It
  # starts with Sidekiq and does nothing unless the BOB_BACKUP_* settings are there.
  unless config[:bob_backup_installed]
    config[:bob_backup_installed] = true
    config.on(:startup) { BobBackup.start_checks }
  end
end
