# frozen_string_literal: true

# BOB Pro addition (SEC-3 C2): sends the job-failure alert email that BobJobAlert queued
# (lib/bob_job_alert.rb), on its own queue, so SMTP waits never hold the failing job's
# Sidekiq thread.
#
# - retry: false. A failed send logs "BobJobAlert: alert not sent (<Class>)" and is
#   dropped; the hour claim stays held. The BobJobAlert handlers skip this class, so its
#   own failures never send another alert.
# - At-least-once: a shutdown while this job waits on SMTP re-queues it, so the same alert
#   can reach BOB_ALERT_EMAIL twice (never a client).
# - The recipient is read from BOB_ALERT_EMAIL when the job runs, not from its arguments;
#   if the variable is unset or blank by then, the alert is dropped.
# - Its argument is one Hash of strings (job class, queue, error class, status, any
#   submission/submitter id, and the UTC first-failure and alert-queued times); every value is checked
#   again before the email is built. An alert queued before the times were added still
#   sends, with "unknown" for both times.
# - Sidekiq::Shutdown (an Interrupt, not a StandardError) is not rescued here: it reaches
#   Sidekiq, which re-queues the job (the at-least-once case above).
class BobJobAlertJob
  include Sidekiq::Job

  QUEUE = 'bob_alerts'

  sidekiq_options queue: QUEUE, retry: false

  def perform(params = {})
    recipient = BobJobAlert.recipient

    return false if recipient.nil?

    facts = BobJobAlert.facts_from_args(params)

    raise ArgumentError, 'unknown alert status' unless facts

    BobAlertMailer.job_failure(recipient, facts).deliver_now!

    true
  rescue StandardError, ScriptError => e
    BobJobAlert.log_failure(e)
  end
end
