# frozen_string_literal: true

# BOB Pro addition (SIGN-BAK-1): an optional encrypted copy of the database and every
# stored file, sent once a month to an Amazon S3 bucket that locks what it receives.
#
# - It is on only when the five BOB_BACKUP_* settings are all there (Settings). With none
#   of them, nothing here runs.
# - An hourly check, in the process that runs Sidekiq, ends runs that stopped, queues a
#   job when a run is due and sends the emails that are due (Notices).
# - The job claims the run in the database (BobBackupRun) and makes the copy (Runner).
# - Everything is encrypted by the age program to a public key before it leaves the
#   process, and no unencrypted copy is written to disk. The app can't open a copy.
# - Failures are recorded as fixed reason codes and logged by class name only: an error
#   message could hold a password or an address.
module BobBackup
  FIRST_CHECK_AFTER = 60
  CHECK_EVERY = 3600

  # Ends a run. The reason is one of the fixed codes in Notices::REASONS.
  class Failed < StandardError
    attr_reader :reason

    def initialize(reason)
      @reason = reason

      super
    end
  end

  # The run was ended by the check or belongs to another worker.
  class Lost < StandardError; end

  module_function

  # Called when Sidekiq starts (config/initializers/sidekiq.rb).
  def start_checks
    return if Settings.new.off?

    Thread.new do
      sleep FIRST_CHECK_AFTER

      loop do
        check
        sleep CHECK_EVERY
      end
    end
  rescue StandardError, ScriptError => e
    log_error('checks not started', e)
  end

  def check
    settings = Settings.new

    return if settings.off?

    BobBackupRun.expire

    return Notices.half_set(settings) unless settings.on?

    Notices.send_due
    BobBackupJob.perform_async if BobBackupRun.due?
  rescue StandardError, ScriptError => e
    log_error('check failed', e)
  end

  # Makes one copy if a run may start now.
  def perform
    settings = Settings.new

    return unless settings.on?

    run = BobBackupRun.claim

    Runner.new(run, settings:, store: S3Store.new(settings)).call if run
  rescue StandardError, ScriptError => e
    log_error('run not started', e)
  end

  def log_error(what, error)
    Rails.logger.error("BobBackup: #{what} (#{error.class.name})")

    nil
  end
end
