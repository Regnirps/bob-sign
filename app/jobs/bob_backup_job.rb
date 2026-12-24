# frozen_string_literal: true

# BOB Pro addition (SIGN-BAK-1): makes the monthly copy (lib/bob_backup.rb). It takes no
# arguments and has no retries: BobBackup decides whether a run may start, records how it
# ended, and tries again by its own rules. A failed run is not a failed job.
class BobBackupJob
  include Sidekiq::Job

  sidekiq_options queue: 'recurrent', retry: false

  delegate :perform, to: :BobBackup
end
