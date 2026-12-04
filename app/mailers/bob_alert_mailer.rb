# frozen_string_literal: true

# BOB Pro addition (SEC-3): the plain-text job-failure alert sent by BobJobAlert. It goes
# through ApplicationMailer, so production uses the same SMTP settings and sender as every
# other bob-sign email. It names the job, never the people or documents it was about. The
# failure and queue times (UTC) let a late or duplicate alert be told apart from a new one.
class BobAlertMailer < ApplicationMailer
  STATUS_LINES = {
    dead: 'dead, no retries left (see Dead on the /jobs page)',
    retrying: 'failed 4 times and is still retrying (retry_count 3; see Retries on the /jobs page)'
  }.freeze

  SUBJECT_WORDS = { dead: 'dead', retrying: 'failing' }.freeze

  def job_failure(recipient, facts)
    status = facts.fetch(:status)

    lines = [
      'A background job on bob-sign has failed.',
      '',
      "Status: #{STATUS_LINES.fetch(status)}",
      "Failed at: #{facts[:failed_at] || 'unknown'} (UTC, when the failure was handled)",
      "Alert queued at: #{facts[:queued_at] || 'unknown'} (UTC)",
      "Job class: #{facts[:job_class]}",
      "Queue: #{facts[:queue]}",
      "Error class: #{facts[:error_class]}"
    ]
    lines << "Submission id: #{facts[:submission_id]}" if facts[:submission_id]
    lines << "Submitter id: #{facts[:submitter_id]}" if facts[:submitter_id]
    lines.push('',
               'The error message is left out because it can contain personal data; the /jobs page shows it.',
               'Other failures of this job class are not emailed for the next hour.',
               "If these times are well before this email's date, the alert was delayed.",
               'Two emails with the same times are one alert sent twice.')

    mail(to: recipient,
         subject: "bob-sign background job #{SUBJECT_WORDS.fetch(status)}: #{facts[:job_class]}",
         body: "#{lines.join("\n")}\n",
         content_type: 'text/plain; charset=UTF-8')
  end
end
