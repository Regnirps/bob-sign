# frozen_string_literal: true

# BOB Pro addition (SEC-3): emails BOB_ALERT_EMAIL when a background job dies, or when a
# job's retry_count reaches 3, so a failing completion job (or other non-mail failure) is
# not silent.
#
# The Sidekiq handlers below only take the hour claim and queue a BobJobAlertJob
# (app/jobs/bob_job_alert_job.rb); they do no SMTP work and no database read. The email is
# sent by that job on its own queue (bob_alerts in config/sidekiq.yml), so a slow SMTP
# server never holds the failing job's thread. Before, a send during an SMTP outage could
# outlast Sidekiq's shutdown timeout, and a redeploy then re-queued a job whose retry or
# Dead entry already existed (a duplicate run, e.g. a second invitation).
#
# Limits, on purpose:
# - The alert job has retry: false and is at-least-once: a shutdown while it waits on SMTP
#   re-queues it, so Brad can get the same alert twice (never a client). Its own failures
#   never trigger another alert: the handlers skip BobJobAlertJob.
# - The recipient is not a job argument: the alert job reads BOB_ALERT_EMAIL when it runs
#   and drops the alert if it is unset or blank then.
# - The alert is sent through the same mail path (ApplicationMailer, same SMTP) as the
#   emails it reports on. SMTP failures (bad credentials, an outage of the app's own SMTP,
#   a missing SMTP_FROM) cannot be reported by this alert: it fails the same way, and only
#   the log line "BobJobAlert: alert not sent (<Class>)" remains. With no SMTP configured,
#   mail goes to :test delivery and the alert is dropped silently (no log line either).
#   The springer bob-sign watch does not cover SMTP either; a backstop is a separate
#   decision.
# - A failed send still uses up that job class's hour: the claim is kept, not released.
#   This deviates from the review checklist rule "release the claim on throw" because
#   releasing it would queue an alert job for every later failure of that class during an
#   SMTP outage, each waiting up to about 40 s on SMTP timeouts (SMTP_OPEN_TIMEOUT +
#   SMTP_READ_TIMEOUT) and filling the alert queue.
# - If queueing the alert job fails (Redis down, or a bad argument), the claim just taken
#   is released (Redis DEL, or Rails.cache.delete for the fallback) and the failure is
#   logged. If the release fails too, the claim stays until it expires (logged).
#
# - Nothing is queued while BOB_ALERT_EMAIL is unset or blank.
# - At most one alert per job class per hour. The claim is a Redis key set with NX and a
#   one-hour expiry, so it holds across Puma workers and restarts; if Redis cannot be
#   reached the claim falls back to Rails.cache (per process).
# - The email carries only the job class, queue, error class, any submission/submitter id
#   found in the job arguments, and two UTC times: the failing job's first failure
#   (Sidekiq's failed_at, "unknown" when the job has none, e.g. a retry: false job dying on
#   its first run) and when the handler queued the alert job, so a late (stranded) or
#   duplicate alert can be told apart from a current one. Never the error message, other arguments, document
#   content, or a signer's name or email. The alert job's arguments carry only those
#   facts, as strings (Sidekiq.strict_args! is on).
# - Nothing here raises into Sidekiq: every failure is logged by class name and dropped.
#
# Hooked in by config/initializers/sidekiq.rb (Sidekiq.configure_server, whose blocks the
# embedded Sidekiq in lib/puma/plugin/sidekiq_embed.rb also runs, through
# Sidekiq.configure_embed).
module BobJobAlert
  ENV_KEY = 'BOB_ALERT_EMAIL'
  ALERT_AT_RETRY_COUNT = 3
  WINDOW_SECONDS = 3600
  CLAIM_KEY_PREFIX = 'bob:job_alert:'
  JOB_RAISED_CONTEXT = 'Job raised exception'
  ALERT_JOB_CLASS = 'BobJobAlertJob'
  STATUSES = { 'dead' => :dead, 'retrying' => :retrying }.freeze
  FACT_NAMES = %w[job_class queue error_class].freeze
  # The failing job's first failure (Sidekiq's failed_at) and when the handler queued the
  # alert job, as UTC ISO 8601 strings in the alert job's own argument.
  TIME_NAMES = %w[first_failed_at queued_at].freeze
  TIME_REGEXP = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/

  ID_KEYS = { 'submission_id' => :submission_id, 'submitter_id' => :submitter_id }.freeze
  GLOBAL_ID_REGEXP = %r{\Agid://[^/]+/(Submission|Submitter)/(\d{1,18})\z}
  GLOBAL_ID_TYPES = { 'Submission' => :submission_id, 'Submitter' => :submitter_id }.freeze
  NAME_REGEXP = /\A[A-Za-z0-9_:.-]{1,200}\z/
  MAX_SCAN_DEPTH = 6

  module_function

  # Sidekiq death handler: retries are used up, or a job with retries off failed.
  def job_died(job, exception)
    notify(job, exception, :dead)
  end

  # Sidekiq error handler: called on every failure, with the job as it was before this
  # failure. Queues the alert when the retry_count Sidekiq stores for this failure is 3
  # (the fourth failed attempt).
  def job_failed(exception, context)
    return false unless context.is_a?(Hash) && context[:context] == JOB_RAISED_CONTEXT

    job = context[:job]

    return false unless job.is_a?(Hash) && retry_count_after_failure(job) == ALERT_AT_RETRY_COUNT

    notify(job, exception, :retrying)
  rescue StandardError, ScriptError => e
    log_failure(e)
  end

  # Sidekiq sets retry_count to 0 on the first failure and adds 1 on each later one.
  def retry_count_after_failure(job)
    count = job['retry_count']

    count.nil? ? 0 : count.to_i + 1
  end

  # Takes the hour claim and queues the alert job. No SMTP work, no database read.
  def notify(job, exception, status)
    return false if recipient.nil?
    return false unless job.is_a?(Hash)

    facts = build_facts(job, exception, status)

    return false if alert_job?(job, facts)

    key = claim_key(facts[:job_class])
    claim = claim_slot(key)

    return false unless claim

    enqueue_alert(facts, key, claim)
  rescue StandardError, ScriptError => e
    log_failure(e)
  end

  # BOB_ALERT_EMAIL, stripped; nil when unset or blank.
  def recipient
    ENV.fetch(ENV_KEY, nil).to_s.strip.presence
  end

  # The alert job's own failures are never alerted on.
  def alert_job?(job, facts)
    facts[:job_class] == ALERT_JOB_CLASS || job['class'].to_s == ALERT_JOB_CLASS ||
      job['wrapped'].to_s == ALERT_JOB_CLASS
  end

  def enqueue_alert(facts, key, claim)
    BobJobAlertJob.perform_async(job_args(facts.merge(queued_at: utc_now)))

    true
  rescue StandardError, ScriptError => e
    release_claim(key, claim)
    Rails.logger.error("BobJobAlert: alert not queued (#{e.class.name})")

    false
  end

  # The alert job's only argument: a Hash with string keys and string values.
  def job_args(facts)
    args = { 'status' => facts.fetch(:status).to_s }

    FACT_NAMES.each { |name| args[name] = facts.fetch(name.to_sym).to_s }
    ID_KEYS.each { |key, name| args[key] = facts[name].to_s if facts[name] }
    TIME_NAMES.each { |name| args[name] = facts[name.to_sym].to_s if facts[name.to_sym] }

    args
  end

  # Turns the alert job's argument back into mailer facts, checking every value again.
  # Returns nil for an unknown status. A time that is missing (an alert queued before the
  # times were added) or not UTC ISO 8601 is left out, and the email shows "unknown".
  def facts_from_args(args)
    return unless args.is_a?(Hash)

    status = STATUSES[args['status'].to_s]

    return unless status

    facts = { status: }

    FACT_NAMES.each { |name| facts[name.to_sym] = safe_name(args[name]) }
    ID_KEYS.each { |key, name| facts[name] = positive_integer(args[key].to_s) }
    TIME_NAMES.each { |name| facts[name.to_sym] = utc_time(args[name]) }

    facts
  end

  def build_facts(job, exception, status)
    ids = record_ids(job['args'])

    {
      status:,
      job_class: safe_name(job['wrapped'].presence || job['class']),
      queue: safe_name(job['queue']),
      error_class: safe_name(exception ? exception.class.name : job['error_class']),
      submission_id: ids[:submission_id],
      submitter_id: ids[:submitter_id],
      first_failed_at: sidekiq_time(job['failed_at'])
    }
  end

  # Sidekiq 8 stores failed_at as integer milliseconds since the epoch; jobs written by
  # older Sidekiq versions have float seconds (as Sidekiq::JobRetry#time_for reads them).
  # Returns a UTC ISO 8601 string, or nil for anything else.
  def sidekiq_time(value)
    time =
      case value
      when Float then Time.at(value).utc if value.finite? && value.positive?
      when Integer then Time.at(value / 1000, value % 1000, :millisecond).utc if value.positive?
      end

    utc_time(time.iso8601) if time
  rescue StandardError
    nil
  end

  def utc_now
    Time.now.utc.iso8601
  end

  # A UTC ISO 8601 time to the second ("2026-12-04T15:03:12Z"), or nil.
  def utc_time(value)
    value = value.to_s

    return unless value.match?(TIME_REGEXP)

    Time.iso8601(value).utc.iso8601 == value ? value : nil
  rescue ArgumentError
    nil
  end

  # Job class, queue and error class names only; anything else reads as "unknown".
  def safe_name(value)
    value = value.to_s

    value.match?(NAME_REGEXP) ? value : 'unknown'
  end

  # Finds submission_id / submitter_id keys (plain Sidekiq jobs) and Submission /
  # Submitter GlobalIDs (ActiveJob jobs such as mailers). Returns positive integers only;
  # no other argument value is ever read out.
  def record_ids(args)
    ids = {}

    collect_ids(args, ids, 0)

    ids
  end

  def collect_ids(value, ids, depth)
    return if depth > MAX_SCAN_DEPTH

    case value
    when Hash
      ID_KEYS.each { |key, name| ids[name] ||= positive_integer(value[key]) }
      value.each_value { |item| collect_ids(item, ids, depth + 1) }
    when Array
      value.each { |item| collect_ids(item, ids, depth + 1) }
    when String
      match = GLOBAL_ID_REGEXP.match(value)

      ids[GLOBAL_ID_TYPES.fetch(match[1])] ||= positive_integer(match[2]) if match
    end
  end

  def positive_integer(value)
    number =
      case value
      when Integer then value
      when /\A\d{1,18}\z/ then value.to_i
      end

    number if number&.positive?
  end

  def claim_key(job_class)
    "#{CLAIM_KEY_PREFIX}#{job_class}"
  end

  # Takes the hour claim for this job class. Returns :redis or :cache (where the claim is
  # held) when this process may queue the alert now, nil otherwise. If Redis cannot be
  # reached the claim falls back to the per-process Rails.cache.
  def claim_slot(key)
    redis_claim(key)
  rescue StandardError
    Rails.cache.write(key, true, unless_exist: true, expires_in: WINDOW_SECONDS) ? :cache : nil
  end

  def redis_claim(key)
    reply = Sidekiq.redis { |conn| conn.call('SET', key, '1', 'NX', 'EX', WINDOW_SECONDS) }

    reply == 'OK' ? :redis : nil
  end

  # Gives the claim back after the alert job could not be queued.
  def release_claim(key, claim)
    if claim == :redis
      Sidekiq.redis { |conn| conn.call('DEL', key) }
    else
      Rails.cache.delete(key)
    end
  rescue StandardError => e
    Rails.logger.error("BobJobAlert: claim not released (#{e.class.name})")
  end

  def log_failure(error)
    Rails.logger.error("BobJobAlert: alert not sent (#{error.class.name})")

    false
  rescue StandardError
    false
  end
end
