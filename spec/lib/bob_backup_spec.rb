# frozen_string_literal: true

RSpec.describe BobBackup, :backup do
  let(:now) { Time.utc(2027, 3, 10, 12) }
  let(:off) { BobBackup::Settings::NAMES.index_with { nil } }

  around do |example|
    with_env(backup_env('BOB_ALERT_EMAIL' => 'alerts@example.com')) { travel_to(now) { example.run } }
  end

  describe '.check' do
    it 'queues one job, with no arguments and no retries, when a run may start' do
      described_class.check

      expect(BobBackupJob.jobs.size).to eq(1)
      expect(BobBackupJob.jobs.first).to include('args' => [], 'retry' => false, 'queue' => 'recurrent')
      expect(YAML.load_file(Rails.root.join('config/sidekiq.yml'))['queues'].map(&:first)).to include('recurrent')
    end

    it 'queues nothing when no run may start' do
      ended_run('failed', now - 1.hour)

      described_class.check

      expect(BobBackupJob.jobs).to be_empty
    end

    it 'ends a run that stopped, also while the settings are half set' do
      [{}, { 'BOB_BACKUP_BUCKET' => nil }].each do |changes|
        run = backup_run(started_at: now - 1.hour)

        with_env(changes) { described_class.check }

        expect(run.reload.reason).to eq('stalled')
      end
    end

    it 'does nothing at all when it is off' do
      run = backup_run(started_at: now - 1.day)
      queries = []
      count = ->(*, payload) { queries << payload[:sql] }

      with_env(off) do
        ActiveSupport::Notifications.subscribed(count, 'sql.active_record') do
          described_class.check
          BobBackupJob.new.perform
        end
      end

      expect(queries).to be_empty
      expect(BobBackupJob.jobs).to be_empty
      expect(run.reload.state).to eq('running')
    end

    it 'logs the class name of an error and does not raise' do
      allow(Rails.logger).to receive(:error)
      allow(BobBackupRun).to receive(:expire).and_raise(ActiveRecord::ConnectionNotEstablished, 'example-secret')

      expect { described_class.check }.not_to raise_error
      expect(Rails.logger).to have_received(:error)
        .with('BobBackup: check failed (ActiveRecord::ConnectionNotEstablished)')
    end
  end

  describe '.start_checks' do
    it 'checks soon after Sidekiq starts and then every hour, also after a check that failed' do
      expect([described_class::FIRST_CHECK_AFTER, described_class::CHECK_EVERY]).to eq([60, 3600])

      stub_const('BobBackup::FIRST_CHECK_AFTER', 0.01)
      stub_const('BobBackup::CHECK_EVERY', 0.01)
      checks = 0
      allow(Rails.logger).to receive(:error)
      allow(BobBackupRun).to receive(:expire) do
        checks += 1
        raise 'example' if checks == 1
      end

      thread = described_class.start_checks

      wait_until { checks >= 3 }
    ensure
      thread&.kill&.join
    end

    it 'starts nothing when it is off' do
      with_env(off) { expect(described_class.start_checks).to be_nil }
    end

    it 'is hooked to the start of Sidekiq, once' do
      config = Sidekiq::Config.new
      allow(Sidekiq).to receive(:configure_server).and_yield(config)
      allow(described_class).to receive(:start_checks)

      2.times { load Rails.root.join('config/initializers/sidekiq.rb') }
      config[:lifecycle_events][:startup].each(&:call)

      expect(described_class).to have_received(:start_checks).once
    end
  end
end
