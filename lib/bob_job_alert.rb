# frozen_string_literal: true

# BOB Pro addition (SEC-3): emails BOB_ALERT_EMAIL when a background job dies, or when a
# job's retry_count reaches 3, so a failing completion job (or other non-mail failure) is
# not silent.
#
# Limits, on purpose:
# - The alert is sent through the same mail path (ApplicationMailer, same SMTP) as the
#   emails it reports on. SMTP failures (bad credentials, an outage of the app's own SMTP,
#   a missing SMTP_FROM) cannot be reported by this alert: it fails the same way, and only
#   the log line "BobJobAlert: alert not sent (<Class>)" remains. With no SMTP configured,
#   mail goes to :test delivery and the alert is dropped silently (no log line either).
#   The springer bob-sign watch does not cover SMTP either; a backstop is a separate
#   decision.
# - A failed alert still uses up that job class's hour: the claim is kept, not released.
#   This deviates from the review checklist rule "release the claim on throw" because
#   releasing it would make every failing job wait up to about 40 s on SMTP timeouts
#   (SMTP_OPEN_TIMEOUT + SMTP_READ_TIMEOUT) during an outage.
#
# - Nothing is sent while BOB_ALERT_EMAIL is unset or blank.
# - At most one email per job class per hour. The claim is a Redis key set with NX and a
#   one-hour expiry, so it holds across Puma workers and restarts; if Redis cannot be
#   reached the claim falls back to Rails.cache (per process).
# - The email carries only the job class, queue, error class and any submission/submitter
#   id found in the job arguments. Never the error message, other arguments, document
#   content, or a signer's name or email.
# - Nothing here raises into Sidekiq: every failure is logged by class name and dropped.
#
# Hooked in by config/initializers/sidekiq.rb (Sidekiq.configure_server, whose blocks the
# embedded Sidekiq in lib/puma/plugin/sidekiq_embed.rb also runs).
module BobJobAlert
  ENV_KEY = 'BOB_ALERT_EMAIL'
  ALERT_AT_RETRY_COUNT = 3
  WINDOW_SECONDS = 3600
  CLAIM_KEY_PREFIX = 'bob:job_alert:'
  JOB_RAISED_CONTEXT = 'Job raised exception'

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
  # failure. Sends when the retry_count Sidekiq stores for this failure is 3 (the fourth
  # failed attempt).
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

  def notify(job, exception, status)
    recipient = ENV.fetch(ENV_KEY, nil).to_s.strip

    return false if recipient.empty?
    return false unless job.is_a?(Hash)

    facts = build_facts(job, exception, status)

    return false unless claim_slot(facts[:job_class])

    BobAlertMailer.job_failure(recipient, facts).deliver_now!

    true
  rescue StandardError, ScriptError => e
    log_failure(e)
  end

  def build_facts(job, exception, status)
    ids = record_ids(job['args'])

    {
      status:,
      job_class: safe_name(job['wrapped'].presence || job['class']),
      queue: safe_name(job['queue']),
      error_class: safe_name(exception ? exception.class.name : job['error_class']),
      submission_id: ids[:submission_id],
      submitter_id: ids[:submitter_id]
    }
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

  # True when this process may send the alert for this job class now.
  def claim_slot(job_class)
    key = "#{CLAIM_KEY_PREFIX}#{job_class}"

    begin
      Sidekiq.redis { |conn| conn.call('SET', key, '1', 'NX', 'EX', WINDOW_SECONDS) } == 'OK'
    rescue StandardError
      Rails.cache.write(key, true, unless_exist: true, expires_in: WINDOW_SECONDS) ? true : false
    end
  end

  def log_failure(error)
    Rails.logger.error("BobJobAlert: alert not sent (#{error.class.name})")

    false
  rescue StandardError
    false
  end
end
