# frozen_string_literal: true

module BackupHelper
  # A key pair made for this run of the tests only.
  KEY_FILE = Rails.root.join('tmp/bob_backup_spec_key').to_s
  BACKUP_ENV = {
    'BOB_BACKUP_BUCKET' => 'example-bucket',
    'BOB_BACKUP_REGION' => 'us-west-2',
    'BOB_BACKUP_ACCESS_KEY_ID' => 'example-login',
    'BOB_BACKUP_SECRET_ACCESS_KEY' => 'example-secret'
  }.freeze

  def self.public_key
    @public_key ||= begin
      FileUtils.rm_f(KEY_FILE)
      system('age-keygen', '-o', KEY_FILE, err: File::NULL, exception: true)

      `age-keygen -y #{KEY_FILE}`.strip
    end
  end

  def with_env(values)
    before = values.keys.index_with { |name| ENV.fetch(name, nil) }
    ENV.update(values)

    yield
  ensure
    ENV.update(before)
  end

  def backup_env(changes = {})
    BACKUP_ENV.merge('BOB_BACKUP_RECIPIENT' => BackupHelper.public_key, **changes)
  end

  def backup_run(attributes = {})
    started = attributes.fetch(:started_at, Time.current)

    BobBackupRun.create!(id: SecureRandom.uuid, token: SecureRandom.hex(16), state: 'running',
                         month: started.utc.strftime('%Y-%m'), started_at: started, heartbeat_at: started,
                         **attributes)
  end

  def ended_run(state, finished_at, attributes = {})
    backup_run(state:, started_at: finished_at - 10.minutes, finished_at:, **attributes)
  end

  def wait_until(seconds = 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds

    until yield
      raise 'nothing happened in time' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
    end
  end
end

RSpec.configure { |config| config.include BackupHelper, :backup }
