# frozen_string_literal: true

RSpec.describe BobBackupRun, :backup do
  let(:now) { Time.utc(2027, 3, 10, 12) }

  describe '.due? and .claim' do
    def expect_startable(startable, at: now)
      expect(described_class.due?(at)).to be(startable)

      run = described_class.claim(at)

      expect(run.present?).to be(startable)
      run
    end

    it 'starts the first run of the month and saves its month and start' do
      run = expect_startable(true).reload

      expect(run).to have_attributes(month: '2027-03', state: 'running', started_at: now, heartbeat_at: now,
                                     sent_at: nil, finished_at: nil)
      expect(run.token).to match(/\A\h{32}\z/)
    end

    it 'waits until 09:00 UTC on the 1st, in UTC whatever the time zone' do
      zone = ActiveSupport::TimeZone['Asia/Tokyo']

      expect_startable(false, at: Time.utc(2027, 3, 1, 8, 59, 59).in_time_zone(zone))
      expect(expect_startable(true, at: Time.utc(2027, 3, 1, 9).in_time_zone(zone)).month).to eq('2027-03')
    end

    it 'does not start a second run in a month that has a copy, and starts one the next month' do
      ended_run('succeeded', now - 8.days)

      expect_startable(false)
      expect_startable(true, at: now + 1.month)
    end

    it 'does not start while a run is running, even one from last month' do
      backup_run(started_at: Time.utc(2027, 2, 28, 23, 50))

      expect_startable(false, at: Time.utc(2027, 3, 1, 9))
    end

    it 'waits 6 hours after the last run ended' do
      ended_run('failed', now - 6.hours + 1.second)

      expect_startable(false)
      expect_startable(true, at: now + 1.second)
    end

    it 'counts only runs of this month that were sent towards the limit of three' do
      ended_run('failed', now - 1.month, sent_at: now - 1.month)
      4.times { |i| ended_run('failed', now - (i + 1).days) }
      2.times { |i| ended_run('failed', now - (i + 1).days, sent_at: now - (i + 1).days) }

      expect(described_class.due?(now)).to be(true)

      ended_run('failed', now - 7.hours, sent_at: now - 7.hours)

      expect_startable(false)
    end
  end

  it 'has an index that allows only one running row' do
    backup_run

    expect { described_class.transaction(requires_new: true) { backup_run } }
      .to raise_error(ActiveRecord::RecordNotUnique)
    expect { 2.times { ended_run('failed', now) } }.not_to raise_error
  end

  describe '.expire' do
    it 'ends a run without a heartbeat for over 30 minutes as stalled' do
      run = backup_run(started_at: now - 2.hours, heartbeat_at: now - 30.minutes)

      described_class.expire(now)
      expect(run.reload.state).to eq('running')

      described_class.expire(now + 1.second)
      expect(run.reload).to have_attributes(state: 'failed', reason: 'stalled', finished_at: now + 1.second)
    end

    it 'ends a run that started over 6 hours ago as timed_out, even with a fresh heartbeat' do
      run = backup_run(started_at: now - 6.hours, heartbeat_at: now)

      described_class.expire(now)
      expect(run.reload.state).to eq('running')

      described_class.expire(now + 1.second)
      expect(run.reload).to have_attributes(state: 'failed', reason: 'timed_out')
    end

    it 'leaves runs that ended alone' do
      runs = [ended_run('succeeded', now - 1.day), ended_run('failed', now - 1.day, reason: 'dump_failed')]

      expect { described_class.expire(now) }.not_to(change { runs.map { |run| run.reload.attributes } })
    end
  end

  describe 'changes by the worker' do
    let(:changes) do
      [:beat, :mark_sent, [:succeed, { bytes: 1 }], [:fail_with, 'error']]
    end

    it 'does nothing once the run has ended, or with another token' do
      ended = ended_run('failed', now, reason: 'stalled')
      other = described_class.find(backup_run.id).tap { |run| run.token = 'other' }

      [ended, other].each do |run|
        expect { changes.each { |change| expect(run.public_send(*change)).to be(false) } }
          .not_to(change { described_class.find(run.id).attributes })
      end
    end

    it 'keeps the first sent time' do
      run = backup_run

      travel_to(now) { expect(run.mark_sent).to be(true) }
      travel_to(now + 1.hour) { expect(run.mark_sent).to be(true) }

      expect(run.reload.sent_at).to eq(now)
    end
  end

  # Two real connections, so the limits hold between processes too. Nothing here rolls back,
  # so it cleans up after itself.
  describe 'two claims at once' do
    self.use_transactional_tests = false

    after { described_class.delete_all }

    def waiting_for_the_lock?
      ActiveRecord::Base.connection.select_value(
        "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event = 'advisory'"
      ).positive?
    end

    # The second claim asks while the first one's transaction is open. By the time it gets the
    # lock, the first run may already have ended; then only the limits stop it.
    [nil, 'failed'].each do |ended_as|
      it "makes one run when the first #{ended_as ? 'has already ended' : 'is still running'}" do
        reached = Queue.new
        go_on = Queue.new

        allow(described_class).to receive(:due?).and_wrap_original do |original, *args|
          if Thread.current[:goes_first]
            reached << true
            go_on.pop
          end

          original.call(*args)
        end

        first = Thread.new do
          Thread.current[:goes_first] = true
          run = described_class.transaction do
            described_class.claim(now).tap { |claimed| claimed.fail_with(ended_as) if ended_as }
          end
          run.id
        end
        reached.pop
        second = Thread.new { described_class.claim(Time.current) }
        wait_until { waiting_for_the_lock? }
        go_on << true

        expect([first.value.present?, second.value]).to eq([true, nil])
        expect(described_class.count).to eq(1)
      end
    end
  end
end
