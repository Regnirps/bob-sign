# frozen_string_literal: true

RSpec.describe BobBackup::Notices, :backup do
  let(:now) { Time.utc(2027, 3, 10, 12) }
  let(:deliveries) { ActionMailer::Base.deliveries }
  let(:sizes) { { bytes: 1_300_000_000, files_count: 1234, missing_count: 0, damaged_count: 0 } }

  around do |example|
    with_env(backup_env('BOB_ALERT_EMAIL' => 'alerts@example.com')) { travel_to(now) { example.run } }
  end

  before { deliveries.clear }

  def check(at: now)
    travel_back
    travel_to(at)
    BobBackup.check
  end

  def subjects
    deliveries.map(&:subject)
  end

  describe 'a copy that was made' do
    it 'is reported once, whoever asks and however often' do
      ended_run('succeeded', now - 2.hours, sizes)

      3.times { |i| check(at: now + i.hours) }

      expect(deliveries.size).to eq(1)
      expect(deliveries.first.to).to eq(['alerts@example.com'])
      expect(deliveries.first.mime_type).to eq('text/plain')
      expect(subjects).to eq(['BOB Sign monthly copy made: March 2027'])
      expect(deliveries.first.body.to_s).to eq(<<~TEXT)
        The March 2027 copy of BOB Sign is stored at Amazon, encrypted and locked.

        Size: 1.21 GB
        Files in it: 1,234
        Files missing from the disk: 0
        Files that don't match their checksum: 0

        There is nothing to do.
      TEXT
    end

    it 'says how many files are missing or damaged' do
      ended_run('succeeded', now - 2.hours, sizes.merge(missing_count: 2, damaged_count: 1))

      check

      expect(deliveries.first.body.to_s).to include(<<~TEXT)
        Files missing from the disk: 2
        Files that don't match their checksum: 1

        The rest of the copy is fine. Its manifest lists the ids of the missing and damaged files; they need a look.
      TEXT
    end

    it 'is not reported when it ended more than 7 days ago' do
      ended_run('succeeded', now - 7.days - 1.second, sizes)
      check
      expect(deliveries).to be_empty

      ended_run('succeeded', now - 7.days, sizes)
      check
      expect(deliveries.size).to eq(1)
    end
  end

  describe 'a month that keeps failing' do
    def fail_times(count, attributes = {})
      Array.new(count) do |i|
        ended_run('failed', now - ((count - i) * 7).hours, reason: 'upload_failed', **attributes)
      end
    end

    it 'is reported once, after the third failure of any kind' do
      fail_times(2)
      check
      expect(deliveries).to be_empty

      ended_run('failed', now - 10.minutes, reason: 'stalled')
      2.times { |i| check(at: now + i.hours) }

      expect(subjects).to eq(['BOB Sign monthly copy is failing: March 2027'])
      expect(deliveries.first.body.to_s).to eq(<<~TEXT)
        BOB Sign has tried 3 times to make its March 2027 copy, and none has worked.

        Last try ended: 2027-03-10 11:50 UTC
        Why it failed: the copy stopped moving, or the app stopped while it was running (stalled)

        It keeps trying this month, 6 hours or more apart. You get an email when one works, but no more emails about failed tries this month.
      TEXT
    end

    it 'says that the last copy is not confirmed, and that the tries are used up, when they were sent' do
      fail_times(3, sent_at: now - 1.day)

      check

      expect(deliveries.first.body.to_s).to end_with(<<~TEXT)
        Why it failed: the upload to the store failed (upload_failed)
        The last copy is not confirmed: some or all of it may be in the store.

        It will not try again for March 2027. The next month's copy starts by itself.
      TEXT
    end

    it 'is not reported when a copy did succeed that month' do
      fail_times(3)
      ended_run('succeeded', now - 1.hour, sizes)

      check

      expect(subjects).to eq(['BOB Sign monthly copy made: March 2027'])
    end

    it 'is still reported in the next month, for up to 7 days' do
      3.times { |i| ended_run('failed', Time.utc(2027, 2, 28, 1 + i), reason: 'dump_failed') }

      check(at: Time.utc(2027, 3, 7, 3, 0, 1))
      expect(deliveries).to be_empty

      check(at: Time.utc(2027, 3, 7, 3))
      expect(subjects).to eq(['BOB Sign monthly copy is failing: February 2027'])
      expect(deliveries.first.body.to_s).to include('It will not try again for February 2027.')
    end
  end

  describe 'no copy for 35 days' do
    def overdue_emails
      subjects.grep(/no monthly copy/).size
    end

    it 'is reported at most weekly, counted from the last copy' do
      ended_run('succeeded', now - 35.days + 1.second, sizes)

      { 0.seconds => 0, 1.second => 1, 7.days => 1, 7.days + 1.second => 2, 15.days => 3 }.each do |after, count|
        check(at: now + after)
        expect([after, overdue_emails]).to eq([after, count])
      end

      expect(subjects.first).to eq('BOB Sign: no monthly copy since 2027-02-03')
      expect(deliveries.first.body.to_s).to eq(<<~TEXT)
        No copy has succeeded since 2027-02-03.

        BOB Sign should store a copy at Amazon every month, so this needs a look.
        This email comes at most once a week until a copy works.
      TEXT
    end

    it 'is counted from the start of the first run when none has succeeded' do
      ended_run('failed', now - 35.days + 10.minutes)
      ended_run('failed', now - 20.days)

      check(at: now - 1.second)
      expect(overdue_emails).to eq(0)

      check
      expect(overdue_emails).to eq(1)
    end

    it 'is not reported before the first run or after a new copy' do
      check
      ended_run('succeeded', now - 60.days, sizes)
      ended_run('succeeded', now - 10.days, sizes)
      check

      expect(overdue_emails).to eq(0)
    end
  end

  describe 'half-set settings' do
    it 'are reported once per UTC day, by name only, and nothing runs' do
      changes = { 'BOB_BACKUP_BUCKET' => nil, 'BOB_BACKUP_REGION' => ' ', 'BOB_BACKUP_RECIPIENT' => 'example-wrong' }

      with_env(changes) do
        [Time.utc(2027, 3, 10), Time.utc(2027, 3, 10, 23, 59), Time.utc(2027, 3, 11)].each { |time| check(at: time) }
      end

      expect(deliveries.size).to eq(2)
      expect(subjects.uniq).to eq(['BOB Sign monthly copy is not running: check its settings'])
      expect(deliveries.first.body.to_s).to eq(<<~TEXT)
        BOB Sign is not making its monthly copy, because its settings are not complete.

        Missing: BOB_BACKUP_BUCKET, BOB_BACKUP_REGION
        Not a valid age public key (age1...): BOB_BACKUP_RECIPIENT

        Fix these settings, or remove all the BOB_BACKUP_ settings to switch the copy off.
        This email comes at most once a day until then.
      TEXT
      expect(deliveries.join).not_to include('example-wrong', 'example-secret', 'example-login')
      expect(BobBackupJob.jobs).to be_empty
    end
  end

  describe 'claims' do
    it 'claims nothing without BOB_ALERT_EMAIL, so the email still goes out once it is set' do
      ended_run('succeeded', now - 2.hours, sizes)

      ['', nil].each do |address|
        with_env('BOB_ALERT_EMAIL' => address) do
          check
          with_env('BOB_BACKUP_BUCKET' => nil) { check }
        end
      end
      expect(BobBackupNotice.count).to eq(0)

      check
      expect(deliveries.size).to eq(1)
    end

    it 'is saved before the email is sent, and a send that fails is logged and not repeated' do
      ended_run('succeeded', now - 2.hours, sizes)
      claimed = nil
      allow(Rails.logger).to receive(:error)
      allow_any_instance_of(Mail::Message).to receive(:deliver!) do
        claimed = BobBackupNotice.count
        raise Net::ReadTimeout, 'example-secret'
      end

      2.times { check }

      expect(claimed).to eq(1)
      expect(Rails.logger).to have_received(:error).once
      expect(Rails.logger).to have_received(:error).with('BobBackup: succeeded notice not sent (Net::ReadTimeout)')
    end
  end
end
