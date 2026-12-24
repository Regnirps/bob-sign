# frozen_string_literal: true

# BOB Pro addition (SIGN-BAK-1): one try at a monthly copy. States: running, then
# succeeded or failed, which are both ends. Every change of state names the state it
# expects, and the worker's own changes also name the token made when it claimed the run,
# so a worker whose run was ended by someone else can change nothing.
class BobBackupRun < ApplicationRecord
  RUNNING = 'running'
  SUCCEEDED = 'succeeded'
  FAILED = 'failed'

  FIRST_HOUR = 9
  REST = 6.hours
  MAX_SENT = 3
  STALE_AFTER = 30.minutes
  TIME_LIMIT = 6.hours
  CLAIM_LOCK = 7_246_224_001

  scope :running, -> { where(state: RUNNING) }
  scope :succeeded, -> { where(state: SUCCEEDED) }
  scope :failed, -> { where(state: FAILED) }
  scope :sent, -> { where.not(sent_at: nil) }

  class << self
    def month_of(time)
      time.getutc.strftime('%Y-%m')
    end

    # The limits on starting a run. What can change under us (a run ending) is read in one
    # statement, so a run is always seen either as running or as just ended.
    def due?(now = Time.current)
      month = month_of(now)

      return false if now < now.getutc.beginning_of_month + FIRST_HOUR.hours
      return false if running.or(succeeded.where(month:)).or(where('finished_at > ?', now - REST)).exists?

      sent.where(month:).count < MAX_SENT
    end

    # Starts a run if every limit still allows it, else returns nil. The lock comes first,
    # in its own statement, so a second caller reads what the first one saved. with_connection
    # gives this transaction's own connection and doesn't keep it after the claim: a run lasts
    # for hours, and a kept connection wouldn't come back after a database restart.
    def claim(now = Time.current)
      transaction(requires_new: true) do
        with_connection { |connection| connection.execute("SELECT pg_advisory_xact_lock(#{CLAIM_LOCK})") }

        if due?(now)
          create!(id: SecureRandom.uuid, token: SecureRandom.hex(16), month: month_of(now), state: RUNNING,
                  started_at: now, heartbeat_at: now)
        end
      end
    end

    # Ends runs whose worker stopped or took too long.
    def expire(now = Time.current)
      { 'stalled' => running.where(heartbeat_at: ...(now - STALE_AFTER)),
        'timed_out' => running.where(started_at: ...(now - TIME_LIMIT)) }.each do |reason, runs|
        runs.update_all(state: FAILED, reason:, finished_at: now)
      end
    end
  end

  # This run, as long as it is still running and still this worker's.
  def claimed
    self.class.running.where(id:, token:)
  end

  def beat
    claimed.update_all(heartbeat_at: Time.current) == 1
  end

  # From here on the run can leave a locked copy behind.
  def mark_sent
    claimed.update_all(['sent_at = COALESCE(sent_at, ?)', Time.current]) == 1
  end

  def succeed(totals)
    claimed.update_all(state: SUCCEEDED, finished_at: Time.current, **totals) == 1
  end

  def fail_with(reason)
    claimed.update_all(state: FAILED, reason:, finished_at: Time.current) == 1
  end
end
