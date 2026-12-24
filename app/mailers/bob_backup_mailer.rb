# frozen_string_literal: true

# BOB Pro addition (SIGN-BAK-1): the plain-text emails about the monthly copy
# (lib/bob_backup/notices.rb). They never name a document, a person or the value of a
# setting.
class BobBackupMailer < ApplicationMailer
  def succeeded(recipient, run)
    lines = [
      "The #{month_name(run.month)} copy of BOB Sign is stored at Amazon, encrypted and locked.",
      '',
      "Size: #{ActiveSupport::NumberHelper.number_to_human_size(run.bytes)}",
      "Files in it: #{number(run.files_count)}",
      "Files missing from the disk: #{number(run.missing_count)}",
      "Files that don't match their checksum: #{number(run.damaged_count)}",
      ''
    ]

    lines <<
      if run.missing_count.zero? && run.damaged_count.zero?
        'There is nothing to do.'
      else
        'The rest of the copy is fine. Its manifest lists the ids of the missing and damaged files; they need a look.'
      end

    send_lines(recipient, "BOB Sign monthly copy made: #{month_name(run.month)}", lines)
  end

  def failing(recipient, last:, failures:, tries_left:)
    lines = [
      "BOB Sign has tried #{failures} times to make its #{month_name(last.month)} copy, and none has worked.",
      '',
      "Last try ended: #{last.finished_at.getutc.strftime('%Y-%m-%d %H:%M')} UTC",
      "Why it failed: #{BobBackup::Notices::REASONS.fetch(last.reason, 'unknown')} (#{last.reason})"
    ]
    lines << 'The last copy is not confirmed: some or all of it may be in the store.' if last.sent_at
    lines.push('',
               if tries_left
                 'It keeps trying this month, 6 hours or more apart. ' \
                   'You get an email when one works, but no more emails about failed tries this month.'
               else
                 "It will not try again for #{month_name(last.month)}. The next month's copy starts by itself."
               end)

    send_lines(recipient, "BOB Sign monthly copy is failing: #{month_name(last.month)}", lines)
  end

  def overdue(recipient, since:)
    date = since.getutc.to_date.iso8601

    send_lines(recipient, "BOB Sign: no monthly copy since #{date}",
               ["No copy has succeeded since #{date}.", '',
                'BOB Sign should store a copy at Amazon every month, so this needs a look.',
                'This email comes at most once a week until a copy works.'])
  end

  def half_set(recipient, missing:, invalid:)
    lines = ['BOB Sign is not making its monthly copy, because its settings are not complete.', '']
    lines << "Missing: #{missing.join(', ')}" if missing.any?
    lines << "Not a valid age public key (age1...): #{invalid.join(', ')}" if invalid.any?
    lines.push('', 'Fix these settings, or remove all the BOB_BACKUP_ settings to switch the copy off.',
               'This email comes at most once a day until then.')

    send_lines(recipient, 'BOB Sign monthly copy is not running: check its settings', lines)
  end

  private

  def send_lines(recipient, subject, lines)
    mail(to: recipient, subject:, body: "#{lines.join("\n")}\n", content_type: 'text/plain; charset=UTF-8')
  end

  def month_name(month)
    Date.strptime(month, '%Y-%m').strftime('%B %Y')
  end

  def number(value)
    ActiveSupport::NumberHelper.number_to_delimited(value)
  end
end
