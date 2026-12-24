# frozen_string_literal: true

module BobBackup
  # The emails about the monthly copy. The check works out from the tables which ones are
  # due, so it doesn't matter who ended a run or whether the app restarted since. Each one
  # is claimed in the database before it is sent, and a send that fails is not repeated.
  # With BOB_ALERT_EMAIL unset nothing is claimed.
  module Notices
    LOOK_BACK = 7.days
    REPEAT_AFTER = 7.days
    OVERDUE_AFTER = 35.days
    FAILURES = 3

    REASONS = {
      'lock_missing' => "the bucket doesn't lock new objects for at least a year (compliance mode)",
      'storage_refused' => 'the store refused the login, or could not be reached',
      'unsupported_storage' => 'documents are not stored on the local disk, and only that can be copied',
      'dump_failed' => 'the database could not be read',
      'encrypt_failed' => 'the encryption program failed',
      'files_failed' => 'a stored file could not be read',
      'files_missing' => 'more than a tenth of the stored files are missing from the disk',
      'manifest_failed' => 'the list of contents could not be written',
      'upload_failed' => 'the upload to the store failed',
      'no_output' => 'the copy stopped moving',
      'stalled' => 'the copy stopped moving, or the app stopped while it was running',
      'timed_out' => 'the copy took more than 6 hours',
      'interrupted' => 'the app was restarted while the copy was running',
      'error' => 'an unexpected error; the app log names its type'
    }.freeze

    module_function

    def send_due(now = Time.current)
      return if recipient.nil?

      copies_made(now)
      months_failing(now)
      overdue(now)
    end

    def half_set(settings, now = Time.current)
      return if recipient.nil?

      deliver('half_set', now.getutc.to_date.iso8601) do |to|
        BobBackupMailer.half_set(to, missing: settings.missing, invalid: settings.invalid)
      end
    end

    def recipient
      BobJobAlert.recipient
    end

    def copies_made(now)
      BobBackupRun.succeeded.where(finished_at: (now - LOOK_BACK)..).order(:finished_at).each do |run|
        deliver('succeeded', run.id) { |to| BobBackupMailer.succeeded(to, run) }
      end
    end

    def months_failing(now)
      BobBackupRun.failed.where(finished_at: (now - LOOK_BACK)..).distinct.pluck(:month).each do |month|
        runs = BobBackupRun.where(month:)
        failures = runs.failed.count

        next if failures < FAILURES || runs.succeeded.exists?

        deliver('failing', month) do |to|
          BobBackupMailer.failing(to, last: runs.failed.order(:finished_at).last, failures:,
                                      tries_left: tries_left?(runs, month, now))
        end
      end
    end

    def tries_left?(runs, month, now)
      month == BobBackupRun.month_of(now) && runs.sent.count < BobBackupRun::MAX_SENT
    end

    # Counted from the last copy that succeeded, or from the first try if none has. The key
    # names the notice before this one, so two processes can't both send the next one.
    def overdue(now)
      since = BobBackupRun.succeeded.maximum(:finished_at) || BobBackupRun.minimum(:started_at)

      return if since.nil? || since > now - OVERDUE_AFTER

      previous = BobBackupNotice.where(kind: 'overdue').order(:id).last

      return if previous && previous.created_at > now - REPEAT_AFTER

      deliver('overdue', "after-#{previous&.id.to_i}") { |to| BobBackupMailer.overdue(to, since:) }
    end

    def deliver(kind, key)
      return unless BobBackupNotice.claim(kind, key)

      yield(recipient).deliver_now!
    rescue StandardError, ScriptError => e
      BobBackup.log_error("#{kind} notice not sent", e)
    end
  end
end
