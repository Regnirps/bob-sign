# frozen_string_literal: true

require 'sidekiq/processor'

RSpec.describe BobJobAlert do
  let(:alert_email) { 'alerts@example.com' }
  let(:redis_commands) { [] }
  let(:redis_keys) { {} }
  let(:failing_redis_commands) { [] }
  let(:deliveries) { ActionMailer::Base.deliveries }
  let(:claim_key) { 'bob:job_alert:SendSubmitterInvitationEmailJob' }
  let(:failure_time) { Time.utc(2026, 12, 4, 15, 3, 12) }
  let(:exception) { ArgumentError.new('550 mailbox jane.signer@example.com unavailable for Jane Signer') }
  let(:invitation_job) do
    {
      'class' => 'SendSubmitterInvitationEmailJob',
      'queue' => 'default',
      'args' => [{ 'submitter_id' => 42 }],
      'jid' => 'abc123',
      'retry_count' => 12,
      'failed_at' => 1_796_288_400_000,
      'error_message' => '550 mailbox jane.signer@example.com unavailable for Jane Signer',
      'error_class' => 'ArgumentError'
    }
  end

  around do |example|
    previous = ENV.fetch('BOB_ALERT_EMAIL', nil)
    ENV['BOB_ALERT_EMAIL'] = alert_email
    example.run
  ensure
    ENV['BOB_ALERT_EMAIL'] = previous
  end

  before do
    deliveries.clear

    commands = redis_commands
    keys = redis_keys
    failing = failing_redis_commands
    connection = Object.new
    connection.define_singleton_method(:call) do |*command|
      commands << command
      name, key, value = command

      raise RedisClient::CannotConnectError if failing.include?(name)

      next(keys.delete(key) ? 1 : 0) if name == 'DEL'
      next nil if keys.key?(key)

      keys[key] = value
      'OK'
    end

    allow(Sidekiq).to receive(:redis).and_yield(connection)
  end

  def alert_jobs
    BobJobAlertJob.jobs
  end

  # Runs the queued alert jobs, as the bob_alerts queue would.
  def send_queued_alerts
    BobJobAlertJob.drain
  end

  describe 'sent' do
    it 'emails the job class, queue, error class, submitter id and times as plain text when a job dies' do
      travel_to(failure_time) { expect(described_class.job_died(invitation_job, exception)).to be(true) }

      send_queued_alerts

      expect(deliveries.size).to eq(1)

      mail = deliveries.first

      expect(mail.to).to eq([alert_email])
      expect(mail.subject).to eq('bob-sign background job dead: SendSubmitterInvitationEmailJob')
      expect(mail.mime_type).to eq('text/plain')
      expect(mail.html_part).to be_nil
      expect(mail.body.to_s).to eq(<<~TEXT)
        A background job on bob-sign has failed.

        Status: dead, no retries left (see Dead on the /jobs page)
        First failed (UTC): 2026-12-03T09:00:00Z
        Alert queued (UTC): 2026-12-04T15:03:12Z
        Job class: SendSubmitterInvitationEmailJob
        Queue: default
        Error class: ArgumentError
        Submitter id: 42

        The error message is left out because it can contain personal data; the /jobs page shows it.
        Other failures of this job class are not emailed for an hour after the alert was queued.
        If the alert queued time is well before this email's date, the alert was delayed.
        Two emails with the same job class and the same alert queued time (not "unknown") are one alert sent twice.
      TEXT
    end

    it 'never includes the error message, signer email or signer name, in the email or the queued job' do
      described_class.job_died(invitation_job, exception)

      queued = alert_jobs.to_json

      send_queued_alerts

      text = "#{deliveries.first}\n#{queued}"

      expect(text).not_to include('jane.signer@example.com')
      expect(text).not_to include('Jane Signer')
      expect(text).not_to include('mailbox')
      expect(text).not_to include('abc123')
    end

    it 'leaves the id lines out when the job has no submission or submitter id' do
      job = { 'class' => 'ReindexAllSearchEntriesJob', 'queue' => 'default', 'args' => [] }

      described_class.job_died(job, RuntimeError.new('boom'))
      send_queued_alerts

      body = deliveries.first.body.to_s

      expect(body).to include("Job class: ReindexAllSearchEntriesJob\nQueue: default\nError class: RuntimeError\n\n")
      expect(body).not_to include('Submission id')
      expect(body).not_to include('Submitter id')
    end

    it 'names the wrapped ActiveJob class and reads ids only from Submission and Submitter GlobalIDs' do
      job = {
        'class' => 'ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper',
        'wrapped' => 'ActionMailer::MailDeliveryJob',
        'queue' => 'mailers',
        'args' => [{
          'job_class' => 'ActionMailer::MailDeliveryJob',
          'arguments' => ['SubmitterMailer', 'documents_copy_email', 'deliver_now',
                          { 'args' => [{ '_aj_globalid' => 'gid://docuseal/Submitter/7' },
                                       { 'to' => 'jane.signer@example.com' },
                                       { '_aj_globalid' => 'gid://docuseal/User/3' }] }]
        }]
      }

      described_class.job_died(job, exception)
      send_queued_alerts

      mail = deliveries.first

      expect(mail.subject).to eq('bob-sign background job dead: ActionMailer::MailDeliveryJob')
      expect(mail.body.to_s).to include("Queue: mailers\nError class: ArgumentError\nSubmitter id: 7\n")
      expect(mail.body.to_s).not_to include('Submission id')
      expect(mail.to_s).not_to include('jane.signer@example.com')
      expect(mail.to_s).not_to include('documents_copy_email')
    end

    it 'reports both ids for a job that carries a submission id and a submitter id' do
      job = { 'class' => 'ProcessSubmitterCompletionJob', 'queue' => 'default',
              'args' => [{ 'submitter_id' => '9', 'submission_id' => 5, 'is_last' => true }] }

      described_class.job_died(job, exception)
      send_queued_alerts

      expect(deliveries.first.body.to_s).to include("Submission id: 5\nSubmitter id: 9\n")
    end

    it 'uses the stored error class and "unknown" for odd names when no exception is given' do
      job = { 'class' => 'Bad class name <jane@example.com>', 'queue' => 'default', 'args' => [],
              'error_class' => 'Net::SMTPFatalError' }

      described_class.job_died(job, nil)
      send_queued_alerts

      body = deliveries.first.body.to_s

      expect(body).to include("Job class: unknown\nQueue: default\nError class: Net::SMTPFatalError\n")
      expect(body).not_to include('jane@example.com')
    end

    it 'sends a retrying alert when the failure brings retry_count to 3' do
      job = invitation_job.merge('retry_count' => 2)

      result = described_class.job_failed(exception, { context: 'Job raised exception', job: })

      expect(result).to be(true)

      send_queued_alerts

      expect(deliveries.size).to eq(1)
      expect(deliveries.first.subject).to eq('bob-sign background job failing: SendSubmitterInvitationEmailJob')
      expect(deliveries.first.body.to_s).to include(
        'Status: failed 4 times and is still retrying (retry_count 3; see Retries on the /jobs page)'
      )
    end

    it 'does not queue a retrying alert at any other retry_count or for other error contexts' do
      results = [nil, 0, 1, 3, 12].map do |count|
        job = count.nil? ? invitation_job.except('retry_count') : invitation_job.merge('retry_count' => count)

        described_class.job_failed(exception, { context: 'Job raised exception', job: })
      end

      expect(results).to eq([false] * 5)

      job = invitation_job.merge('retry_count' => 2)

      expect(described_class.job_failed(exception, { context: 'Error calling death handler', job: })).to be(false)
      expect(described_class.job_failed(exception, { context: 'Job raised exception' })).to be(false)
      expect(described_class.job_failed(exception, nil)).to be(false)
      expect(alert_jobs).to be_empty
      expect(deliveries).to be_empty
    end
  end

  describe 'queued, not sent, by the handler' do
    it 'queues one BobJobAlertJob (retry: false, queue bob_alerts) and does no SMTP work or database read' do
      allow(BobAlertMailer).to receive(:job_failure).and_call_original
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }

      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
        travel_to(failure_time) { expect(described_class.job_died(invitation_job, exception)).to be(true) }
      end

      expect(queries).to be_empty
      expect(deliveries).to be_empty
      expect(BobAlertMailer).not_to have_received(:job_failure)

      expect(alert_jobs.size).to eq(1)

      queued = alert_jobs.first

      expect(queued['queue']).to eq('bob_alerts')
      expect(queued['retry']).to be(false)
      expect(queued['args']).to eq([{ 'status' => 'dead', 'job_class' => 'SendSubmitterInvitationEmailJob',
                                      'queue' => 'default', 'error_class' => 'ArgumentError',
                                      'submitter_id' => '42', 'first_failed_at' => '2026-12-03T09:00:00Z',
                                      'queued_at' => '2026-12-04T15:03:12Z' }])
      expect(queued['args'].to_json).not_to include(alert_email)
    end

    it 'lists the bob_alerts queue at weight 1 in config/sidekiq.yml' do
      queues = YAML.load_file(Rails.root.join('config/sidekiq.yml'))['queues']

      expect(queues).to include(['bob_alerts', 1])
      expect(BobJobAlertJob.get_sidekiq_options).to include('queue' => 'bob_alerts', 'retry' => false)
    end

    it 'queues with Sidekiq.strict_args! on: string keys and string values only' do
      expect(Sidekiq::Config::DEFAULTS[:on_complex_arguments]).to eq(:raise)
      expect { BobJobAlertJob.perform_async({ status: :dead }) }.to raise_error(ArgumentError)

      job = { 'class' => 'ProcessSubmitterCompletionJob', 'queue' => 'default',
              'args' => [{ 'submitter_id' => 9, 'submission_id' => 5 }] }

      travel_to(failure_time) do
        expect(described_class.job_failed(exception, { context: 'Job raised exception',
                                                       job: job.merge('retry_count' => 2) })).to be(true)
      end

      args = alert_jobs.last['args']

      expect(args).to eq([{ 'status' => 'retrying', 'job_class' => 'ProcessSubmitterCompletionJob',
                            'queue' => 'default', 'error_class' => 'ArgumentError',
                            'submission_id' => '5', 'submitter_id' => '9',
                            'queued_at' => '2026-12-04T15:03:12Z' }])
      expect(args.first.keys + args.first.values).to all(be_a(String))
    end

    it 'reads BOB_ALERT_EMAIL when the alert job runs, and drops the alert if it is unset then' do
      described_class.job_died(invitation_job, exception)
      ENV.delete('BOB_ALERT_EMAIL')

      expect(BobJobAlertJob.new.perform(alert_jobs.first['args'].first)).to be(false)
      expect(deliveries).to be_empty

      ENV['BOB_ALERT_EMAIL'] = 'other@example.com'
      send_queued_alerts

      expect(deliveries.map(&:to)).to eq([['other@example.com']])
    end

    it 'drops a queued alert with an unknown status, logging it' do
      allow(Rails.logger).to receive(:error)

      expect(BobJobAlertJob.new.perform({ 'status' => 'other', 'job_class' => 'X' })).to be(false)
      expect(deliveries).to be_empty
      expect(Rails.logger).to have_received(:error).with('BobJobAlert: alert not sent (ArgumentError)')
    end
  end

  describe 'first-failure and alert-queued times' do
    let(:alert_args) do
      { 'status' => 'dead', 'job_class' => 'SendSubmitterInvitationEmailJob', 'queue' => 'default',
        'error_class' => 'ArgumentError', 'submitter_id' => '42' }
    end
    let(:times) { { 'first_failed_at' => '2026-12-03T09:00:00Z', 'queued_at' => '2026-12-04T15:03:12Z' } }

    def time_lines(first_failed, queued)
      "First failed (UTC): #{first_failed}\nAlert queued (UTC): #{queued}\n"
    end

    it 'states when the job first failed and when the alert was queued, so a late alert is recognizable' do
      travel_to(failure_time) { described_class.job_died(invitation_job, exception) }
      travel_to(failure_time + 2.days) { send_queued_alerts }

      expect(deliveries.first.body.to_s).to include(
        "Status: dead, no retries left (see Dead on the /jobs page)\n" \
        "#{time_lines('2026-12-03T09:00:00Z', '2026-12-04T15:03:12Z')}" \
        "Job class: SendSubmitterInvitationEmailJob\n"
      )
    end

    it "reads the failing job's failed_at from the error handler's copy of the job (before this failure)" do
      job = invitation_job.merge('retry_count' => 2)

      travel_to(failure_time) do
        described_class.job_failed(exception, { context: 'Job raised exception', job: })
      end

      expect(alert_jobs.first['args'].first).to include(times)
    end

    it 'reads integer milliseconds (Sidekiq 8) and float seconds (older Sidekiq) for failed_at' do
      travel_to(failure_time) do
        described_class.job_died(invitation_job.merge('failed_at' => 1_796_288_400_999), exception)
        redis_keys.clear
        described_class.job_died(invitation_job.merge('failed_at' => 1_796_288_400.5), exception)
      end

      expect(alert_jobs.map { |job| job['args'].first['first_failed_at'] })
        .to eq(%w[2026-12-03T09:00:00Z 2026-12-03T09:00:00Z])
    end

    it 'leaves the first-failure time out when failed_at is missing or odd, and the line reads "unknown"' do
      [nil, '1796288400000', -5, 0, Float::NAN, [1_796_288_400_000], 10**40].each do |value|
        redis_keys.clear
        job = value.nil? ? invitation_job.except('failed_at') : invitation_job.merge('failed_at' => value)

        travel_to(failure_time) { expect(described_class.job_died(job, exception)).to be(true) }
      end

      expect(alert_jobs.flat_map { |job| job['args'].first.keys }).not_to include('first_failed_at')
      expect(alert_jobs.map { |job| job['args'].first['queued_at'] }).to all(eq('2026-12-04T15:03:12Z'))

      deliveries.clear
      send_queued_alerts

      expect(deliveries.map { |mail| mail.body.to_s })
        .to all(include(time_lines('unknown', '2026-12-04T15:03:12Z')))
    end

    it 'gives a duplicate run of the same alert job the same times' do
      travel_to(failure_time) { described_class.job_died(invitation_job, exception) }

      args = alert_jobs.first['args'].first

      travel_to(failure_time + 1.minute) do
        BobJobAlertJob.new.perform(args)
        BobJobAlertJob.new.perform(args)
      end

      bodies = deliveries.map { |mail| mail.body.to_s }

      expect(bodies.size).to eq(2)
      expect(bodies.uniq.size).to eq(1)
      expect(bodies.first).to include(time_lines('2026-12-03T09:00:00Z', '2026-12-04T15:03:12Z'))
    end

    it 'gives two job classes alerted in the same second their own email each, with the same queued time' do
      travel_to(failure_time) do
        described_class.job_died(invitation_job, exception)
        described_class.job_died(invitation_job.merge('class' => 'ProcessSubmitterCompletionJob'), exception)
      end

      send_queued_alerts

      expect(deliveries.size).to eq(2)
      expect(deliveries.map(&:subject)).to eq(['bob-sign background job dead: SendSubmitterInvitationEmailJob',
                                               'bob-sign background job dead: ProcessSubmitterCompletionJob'])
      expect(deliveries.map { |mail| mail.body.to_s[/^Alert queued \(UTC\): .*$/] })
        .to eq(['Alert queued (UTC): 2026-12-04T15:03:12Z'] * 2)
      expect(deliveries.map { |mail| mail.body.to_s[/^Job class: .*$/] })
        .to eq(['Job class: SendSubmitterInvitationEmailJob', 'Job class: ProcessSubmitterCompletionJob'])
    end

    it 'does not call two time-less alerts for the same job class a duplicate' do
      2.times { BobJobAlertJob.new.perform(alert_args) }

      bodies = deliveries.map { |mail| mail.body.to_s }

      expect(bodies.size).to eq(2)
      expect(bodies).to all(include("Alert queued (UTC): unknown\n"))
      expect(bodies).to all(include('Two emails with the same job class and the same alert queued time ' \
                                    "(not \"unknown\") are one alert sent twice.\n"))
      expect(bodies.join).not_to match(/same alert queued time are one alert/)
    end

    it 'keeps a valid UTC ISO 8601 time' do
      expect(described_class.facts_from_args(alert_args.merge(times)))
        .to include(first_failed_at: '2026-12-03T09:00:00Z', queued_at: '2026-12-04T15:03:12Z')
    end

    it 'still sends an argument with no time keys (queued by 489e99d or stranded), with "unknown" for both' do
      expect(BobJobAlertJob.new.perform(alert_args)).to be(true)

      expect(deliveries.first.body.to_s).to include(time_lines('unknown', 'unknown'))
    end

    it 'drops a malformed time or one with extra text, shows "unknown", and never prints it' do
      bad_times = ['2026-12-04T10:03:12-05:00', '2026-12-04 15:03:12', '2026-12-04T15:03:12.5Z',
                   '2026-02-30T00:00:00Z', "2026-12-04T15:03:12Z\njane.signer@example.com",
                   '2026-12-04T15:03:12Z jane.signer@example.com', 'at 2026-12-04T15:03:12Z',
                   'jane.signer@example.com', 1_796_396_592, ['2026-12-04T15:03:12Z'], nil]

      bad_times.each do |value|
        deliveries.clear

        expect(described_class.facts_from_args(alert_args.merge('first_failed_at' => value, 'queued_at' => value)))
          .to include(first_failed_at: nil, queued_at: nil)
        expect(BobJobAlertJob.new.perform(alert_args.merge('first_failed_at' => value, 'queued_at' => value)))
          .to be(true)

        body = deliveries.first.body.to_s

        expect(body).to include(time_lines('unknown', 'unknown'))
        expect(body).not_to include('jane.signer@example.com', '05:00', '2026-02-30')
      end
    end

    it 'still rejects only an unknown status, and checks names and ids as before, with times present' do
      allow(Rails.logger).to receive(:error)

      expect(BobJobAlertJob.new.perform(alert_args.merge(times, 'status' => 'other'))).to be(false)
      expect(BobJobAlertJob.new.perform('not a hash')).to be(false)
      expect(deliveries).to be_empty
      expect(Rails.logger).to have_received(:error).with('BobJobAlert: alert not sent (ArgumentError)').twice

      BobJobAlertJob.new.perform(alert_args.merge(times, 'job_class' => 'Jane <jane.signer@example.com>',
                                                         'submitter_id' => '-1', 'submission_id' => 'x'))

      body = deliveries.first.body.to_s

      expect(body).to include(time_lines('2026-12-03T09:00:00Z', '2026-12-04T15:03:12Z'))
      expect(body).to include("Job class: unknown\n")
      expect(body).not_to include('jane.signer@example.com', 'Submitter id', 'Submission id')
    end
  end

  describe 'rate-limited' do
    it 'queues one alert per job class per hour, using a Redis key set with NX and a one-hour expiry' do
      described_class.job_died(invitation_job, exception)
      described_class.job_died(invitation_job.merge('args' => [{ 'submitter_id' => 43 }]), exception)
      described_class.job_failed(exception, { context: 'Job raised exception',
                                              job: invitation_job.merge('retry_count' => 2) })

      expect(alert_jobs.size).to eq(1)
      expect(redis_commands.first).to eq(['SET', claim_key, '1', 'NX', 'EX', 3600])

      send_queued_alerts

      expect(deliveries.size).to eq(1)
    end

    it 'still sends for a different job class inside the same hour' do
      described_class.job_died(invitation_job, exception)
      described_class.job_died(invitation_job.merge('class' => 'ProcessSubmitterCompletionJob'), exception)
      send_queued_alerts

      expect(deliveries.map(&:subject)).to eq([
                                                'bob-sign background job dead: SendSubmitterInvitationEmailJob',
                                                'bob-sign background job dead: ProcessSubmitterCompletionJob'
                                              ])
    end

    it 'sends again once the hour key has expired' do
      described_class.job_died(invitation_job, exception)
      redis_keys.clear
      described_class.job_died(invitation_job, exception)
      send_queued_alerts

      expect(deliveries.size).to eq(2)
    end

    it 'falls back to Rails.cache when Redis cannot be reached, still one alert per hour' do
      allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      expect(described_class.job_died(invitation_job, exception)).to be(true)
      expect(described_class.job_died(invitation_job, exception)).to be(false)

      send_queued_alerts

      expect(deliveries.size).to eq(1)
    end
  end

  describe 'unset variable' do
    it 'does nothing, and uses no rate-limit slot, when BOB_ALERT_EMAIL is unset' do
      ENV.delete('BOB_ALERT_EMAIL')

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(described_class.job_failed(exception, { context: 'Job raised exception',
                                                     job: invitation_job.merge('retry_count' => 2) })).to be(false)

      expect(alert_jobs).to be_empty
      expect(deliveries).to be_empty
      expect(Sidekiq).not_to have_received(:redis)
    end

    it 'does nothing when BOB_ALERT_EMAIL is blank' do
      ENV['BOB_ALERT_EMAIL'] = '  '

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(alert_jobs).to be_empty
      expect(deliveries).to be_empty
    end
  end

  describe 'mailer failure' do
    it 'logs and does not raise when delivery fails in the alert job' do
      allow_any_instance_of(Mail::Message).to receive(:deliver!).and_raise(Net::ReadTimeout)
      allow(Rails.logger).to receive(:error)

      expect(described_class.job_died(invitation_job, exception)).to be(true)
      expect(BobJobAlertJob.new.perform(alert_jobs.first['args'].first)).to be(false)
      expect { send_queued_alerts }.not_to raise_error
      expect(Rails.logger).to have_received(:error).with('BobJobAlert: alert not sent (Net::ReadTimeout)').twice
    end

    it 'keeps the hour claim after a failed send, so a second failure in the hour queues nothing' do
      attempts = 0
      allow_any_instance_of(Mail::Message).to receive(:deliver!).and_wrap_original do |original, *args|
        attempts += 1
        raise Net::ReadTimeout if attempts == 1

        original.call(*args)
      end

      expect(described_class.job_died(invitation_job, exception)).to be(true)
      send_queued_alerts
      expect(described_class.job_died(invitation_job, exception)).to be(false)
      send_queued_alerts

      expect(attempts).to eq(1)
      expect(deliveries).to be_empty
      expect(redis_keys).to have_key(claim_key)
      expect(redis_commands.map(&:first)).not_to include('DEL')
    end

    it 'does not raise when building the email fails in the alert job' do
      allow(BobAlertMailer).to receive(:job_failure).and_raise(KeyError, 'SMTP_FROM')

      expect(described_class.job_died(invitation_job, exception)).to be(true)
      expect(described_class.job_failed(exception, { context: 'Job raised exception',
                                                     job: invitation_job.merge('retry_count' => 2,
                                                                               'class' => 'OtherJob') }))
        .to be(true)
      expect { send_queued_alerts }.not_to raise_error
      expect(deliveries).to be_empty
    end

    it 'returns false without raising when both Redis and the cache fail' do
      allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
      allow(Rails.cache).to receive(:write).and_raise(IOError)

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(alert_jobs).to be_empty
      expect(deliveries).to be_empty
    end
  end

  describe 'alert job failures' do
    it 'never alerts on a failing BobJobAlertJob, from either handler, and takes no claim' do
      alert_job = { 'class' => 'BobJobAlertJob', 'queue' => 'bob_alerts', 'retry' => false,
                    'args' => [{ 'status' => 'dead', 'job_class' => 'SendSubmitterInvitationEmailJob' }] }

      error_context = { context: 'Job raised exception', job: alert_job.merge('retry_count' => 2) }

      expect(described_class.job_died(alert_job, Net::ReadTimeout.new)).to be(false)
      expect(described_class.job_failed(Net::ReadTimeout.new, error_context)).to be(false)

      expect(alert_jobs).to be_empty
      expect(redis_commands).to be_empty
    end
  end

  describe 'enqueue failure' do
    before { allow(Rails.logger).to receive(:error) }

    it 'is swallowed and logged when Redis is down or an argument is bad' do
      [RedisClient::CannotConnectError, ArgumentError].each do |error|
        allow(BobJobAlertJob).to receive(:perform_async).and_raise(error)

        expect { expect(described_class.job_died(invitation_job, exception)).to be(false) }.not_to raise_error
        expect(Rails.logger).to have_received(:error).with("BobJobAlert: alert not queued (#{error.name})")
      end

      expect(deliveries).to be_empty
    end

    it 'releases the Redis claim it just took, so the next failure of that class can alert' do
      allow(BobJobAlertJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      described_class.job_died(invitation_job, exception)

      expect(redis_commands).to eq([['SET', claim_key, '1', 'NX', 'EX', 3600], ['DEL', claim_key]])
      expect(redis_keys).not_to have_key(claim_key)

      allow(BobJobAlertJob).to receive(:perform_async).and_call_original

      expect(described_class.job_died(invitation_job, exception)).to be(true)
      expect(alert_jobs.size).to eq(1)
    end

    it 'releases a Rails.cache fallback claim with Rails.cache.delete' do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
      allow(Rails).to receive(:cache).and_return(cache)
      allow(cache).to receive(:delete).and_call_original
      allow(BobJobAlertJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(cache).to have_received(:delete).with(claim_key)
      expect(cache.exist?(claim_key)).to be(false)
    end

    it 'logs and keeps the claim when the release fails too' do
      allow(BobJobAlertJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)
      failing_redis_commands << 'DEL'

      expect { expect(described_class.job_died(invitation_job, exception)).to be(false) }.not_to raise_error
      expect(redis_keys).to have_key(claim_key)
      expect(Rails.logger).to have_received(:error)
        .with('BobJobAlert: claim not released (RedisClient::CannotConnectError)')
      expect(Rails.logger).to have_received(:error)
        .with('BobJobAlert: alert not queued (RedisClient::CannotConnectError)')
    end
  end

  # docs/controller/machines/bob-sign.md BS-11, the two shutdown cases. Sidekiq::Shutdown is
  # an Interrupt, not a StandardError, so neither the handler nor the alert job rescues it.
  describe 'Sidekiq::Shutdown' do
    before { allow(Rails.logger).to receive(:error) }

    def expect_no_bob_job_alert_log
      expect(Rails.logger).not_to have_received(:error).with(/\ABobJobAlert:/)
    end

    it 'is not a StandardError or ScriptError' do
      expect(Sidekiq::Shutdown.ancestors).to include(Interrupt)
      expect(Sidekiq::Shutdown.ancestors).not_to include(StandardError, ScriptError)
    end

    context 'when raised between the claim SET and the push' do
      before { allow(BobJobAlertJob).to receive(:perform_async).and_raise(Sidekiq::Shutdown) }

      it 'propagates from the death handler: no alert job, claim held, no "alert not sent" log' do
        expect { described_class.job_died(invitation_job, exception) }.to raise_error(Sidekiq::Shutdown)

        expect(alert_jobs).to be_empty
        expect(redis_commands).to eq([['SET', claim_key, '1', 'NX', 'EX', 3600]])
        expect(redis_keys).to have_key(claim_key)
        expect_no_bob_job_alert_log
      end

      it 'propagates from the error handler the same way' do
        context = { context: 'Job raised exception', job: invitation_job.merge('retry_count' => 2) }

        expect { described_class.job_failed(exception, context) }.to raise_error(Sidekiq::Shutdown)

        expect(alert_jobs).to be_empty
        expect(redis_keys).to have_key(claim_key)
        expect(redis_commands.map(&:first)).not_to include('DEL')
        expect_no_bob_job_alert_log
      end

      it 'propagates out of notify itself' do
        expect { described_class.notify(invitation_job, exception, :dead) }.to raise_error(Sidekiq::Shutdown)

        expect(alert_jobs).to be_empty
        expect(redis_keys).to have_key(claim_key)
        expect_no_bob_job_alert_log
      end

      it 'leaves that job class silent while the claim is held' do
        expect { described_class.job_died(invitation_job, exception) }.to raise_error(Sidekiq::Shutdown)

        allow(BobJobAlertJob).to receive(:perform_async).and_call_original

        expect(described_class.job_died(invitation_job, exception)).to be(false)
        expect(alert_jobs).to be_empty
      end
    end

    context 'when it interrupts BobJobAlertJob' do
      let!(:args) do
        described_class.job_died(invitation_job, exception)
        alert_jobs.first['args'].first
      end

      it 'propagates while the email is built, not logged as "alert not sent"' do
        allow(BobAlertMailer).to receive(:job_failure).and_raise(Sidekiq::Shutdown)

        expect { BobJobAlertJob.new.perform(args) }.to raise_error(Sidekiq::Shutdown)
        expect(deliveries).to be_empty
        expect_no_bob_job_alert_log
      end

      it 'propagates while it waits on SMTP, not logged as "alert not sent"' do
        allow_any_instance_of(Mail::Message).to receive(:deliver!).and_raise(Sidekiq::Shutdown)

        expect { BobJobAlertJob.new.perform(args) }.to raise_error(Sidekiq::Shutdown)
        expect(deliveries).to be_empty
        expect_no_bob_job_alert_log
      end
    end
  end

  describe 'Sidekiq hooks' do
    # Fresh handler arrays: Sidekiq::Config.new otherwise shares them with every config.
    let(:config) { Sidekiq::Config.new(error_handlers: [], death_handlers: []) }

    before do
      allow(Sidekiq).to receive(:configure_server).and_yield(config)
    end

    def load_initializer
      load Rails.root.join('config/initializers/sidekiq.rb').to_s
    end

    it 'adds one death handler and one error handler, once' do
      death_count = config.death_handlers.size
      error_count = config.error_handlers.size

      load_initializer
      load_initializer

      expect(config.death_handlers.size).to eq(death_count + 1)
      expect(config.error_handlers.size).to eq(error_count + 1)
    end

    it 'queues alerts from the death handler and from the error handler at retry_count 3' do
      load_initializer

      config.death_handlers.last.call(invitation_job, exception)
      config.error_handlers.last.call(exception, { context: 'Job raised exception',
                                                   job: invitation_job.merge('class' => 'OtherJob',
                                                                             'retry_count' => 2) }, config)

      expect(deliveries).to be_empty

      send_queued_alerts

      expect(deliveries.map(&:subject)).to eq(['bob-sign background job dead: SendSubmitterInvitationEmailJob',
                                               'bob-sign background job failing: OtherJob'])
    end

    it 'does not raise from either handler when the alert fails' do
      load_initializer
      allow(BobJobAlertJob).to receive(:perform_async).and_raise(StandardError)
      allow(BobAlertMailer).to receive(:job_failure).and_raise(StandardError)

      expect { config.death_handlers.last.call(invitation_job, exception) }.not_to raise_error
      expect do
        config.error_handlers.last.call(exception, { context: 'Job raised exception',
                                                     job: invitation_job.merge('retry_count' => 2) }, config)
      end.not_to raise_error
    end
  end

  # A failing job run through Sidekiq's real Processor and JobRetry, with Sidekiq::Testing
  # disabled, over a stand-in Redis connection that records every command. No Redis server.
  describe 'through Sidekiq JobRetry with testing disabled' do
    let(:recorded) { [] }
    let(:embed_config) { Sidekiq::Config.new(error_handlers: [], death_handlers: []) }
    let(:redis_pool) do
      log = recorded
      keys = {}
      connection = Class.new do
        define_method(:call) do |*command|
          log << command
          name, key = command

          case name.to_s.upcase
          when 'SET'
            next nil if keys.key?(key)

            keys[key] = true
            'OK'
          when 'DEL' then keys.delete(key) ? 1 : 0
          end
        end
        define_method(:pipelined) do |&block|
          block.call(self)
          []
        end
        define_method(:multi) do |&block|
          block.call(self)
          []
        end
        # zadd, lpush, sadd and the rest, as Sidekiq's Redis adapter sends them.
        define_method(:method_missing) do |name, *args|
          log << [name.to_s, *args]
          1
        end
        define_method(:respond_to_missing?) { |*| true }
      end.new

      Object.new.tap { |pool| pool.define_singleton_method(:with) { |&block| block.call(connection) } }
    end

    let(:failing_job_class) do
      Class.new do
        include Sidekiq::Job

        def perform(*)
          raise ArgumentError, 'boom for jane.signer@example.com'
        end
      end
    end

    let(:job) do
      { 'class' => 'BobAlertSpecFailingJob', 'queue' => 'default', 'jid' => 'job1', 'retry' => true,
        'args' => [{ 'submission_id' => 5 }] }
    end

    around do |example|
      previous_pool = Thread.current[:sidekiq_redis_pool]
      Thread.current[:sidekiq_redis_pool] = redis_pool
      Sidekiq::Testing.disable! { example.run }
    ensure
      Thread.current[:sidekiq_redis_pool] = previous_pool
    end

    before do
      stub_const('BobAlertSpecFailingJob', failing_job_class)
      allow(Sidekiq).to receive(:default_configuration).and_return(embed_config)
      allow(Sidekiq).to receive(:redis).and_call_original
      embed_config.logger = Rails.logger

      # As lib/puma/plugin/sidekiq_embed.rb does.
      Sidekiq.configure_embed do |config|
        config.queues = YAML.load_file(Rails.root.join('config/sidekiq.yml'))['queues']
        config[:max_retries] = 13
      end
    end

    # Sidekiq::Processor#process, as a processor thread runs it for a fetched job; it
    # re-raises the job's error after the retry or Dead entry and the handlers.
    def run_job(job, error = ArgumentError)
      processor = Sidekiq::Processor.new(embed_config.default_capsule)
      unit_of_work = Struct.new(:job, :queue_name, :acknowledge)

      expect { processor.send(:process, unit_of_work.new(Sidekiq.dump_json(job), job['queue'])) }
        .to raise_error(error)
    end

    def commands(name, first_arg = nil)
      recorded.select { |cmd| cmd.first.to_s.casecmp?(name) && (first_arg.nil? || cmd[1] == first_arg) }
    end

    def queued_alert_payloads
      commands('lpush', 'queue:bob_alerts').flat_map { |cmd| Array(cmd[2]) }.map { |json| JSON.parse(json) }
    end

    it 'installs the handlers through Sidekiq.configure_embed, once, and loads the bob_alerts queue' do
      expect(embed_config[:bob_job_alert_installed]).to be(true)
      expect(embed_config.death_handlers.size).to eq(1)
      expect(embed_config.error_handlers.size).to eq(2)

      Sidekiq.configure_embed { |config| config[:max_retries] = 13 }

      expect(embed_config.death_handlers.size).to eq(1)
      expect(embed_config.error_handlers.size).to eq(2)
      expect(embed_config.default_capsule.queues).to include('bob_alerts')
    end

    it 'queues exactly one alert job on the 4th failed run, and none on the first three' do
      [nil, 0, 1].each do |count|
        run_job(count.nil? ? job : job.merge('retry_count' => count))
      end

      expect(commands('zadd', 'retry').size).to eq(3)
      expect(queued_alert_payloads).to be_empty

      run_job(job.merge('retry_count' => 2, 'failed_at' => 1_796_288_400_000))

      expect(commands('zadd', 'retry').size).to eq(4)
      expect(commands('set').pluck(1)).to eq(['bob:job_alert:BobAlertSpecFailingJob'])

      payloads = queued_alert_payloads

      expect(payloads.size).to eq(1)
      expect(payloads.first).to include('class' => 'BobJobAlertJob', 'queue' => 'bob_alerts', 'retry' => false)
      expect(payloads.first['args'].first.except('first_failed_at', 'queued_at'))
        .to eq({ 'status' => 'retrying', 'job_class' => 'BobAlertSpecFailingJob',
                 'queue' => 'default', 'error_class' => 'ArgumentError', 'submission_id' => '5' })
      expect(payloads.first['args'].first['first_failed_at']).to eq('2026-12-03T09:00:00Z')
      expect(payloads.first['args'].first['queued_at']).to match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/)
      expect(commands('lpush').to_s).not_to include('jane.signer@example.com', alert_email)
      expect(deliveries).to be_empty
    end

    it 'queues exactly one alert job when a job with no retries left enters the Dead set' do
      run_job(job.merge('retry_count' => 12))

      expect(commands('zadd', 'dead').size).to eq(1)
      expect(commands('zadd', 'retry')).to be_empty

      payloads = queued_alert_payloads

      expect(payloads.size).to eq(1)
      expect(payloads.first['args'].first).to include('status' => 'dead', 'job_class' => 'BobAlertSpecFailingJob')
      expect(deliveries).to be_empty
    end

    it 'queues no alert job and keeps the claim when Sidekiq::Shutdown hits the error handler between SET and push' do
      allow(BobJobAlertJob).to receive(:perform_async).and_raise(Sidekiq::Shutdown)
      allow(Rails.logger).to receive(:error)

      run_job(job.merge('retry_count' => 2))

      expect(commands('zadd', 'retry').size).to eq(1)
      expect(commands('set').pluck(1)).to eq(['bob:job_alert:BobAlertSpecFailingJob'])
      expect(commands('del')).to be_empty
      expect(queued_alert_payloads).to be_empty
      # Sidekiq::Config#handle_exception rescues Exception around each error handler.
      expect(Rails.logger).to have_received(:error).with('!!! ERROR HANDLER THREW AN ERROR !!!')
      expect(Rails.logger).not_to have_received(:error).with(/\ABobJobAlert:/)
    end

    it 'lets Sidekiq::Shutdown escape the death handler, unacknowledged, with no alert job queued' do
      allow(BobJobAlertJob).to receive(:perform_async).and_raise(Sidekiq::Shutdown)
      allow(Rails.logger).to receive(:error)
      acknowledged = []
      unit_of_work = Struct.new(:job, :queue_name) do
        define_method(:acknowledge) { acknowledged << job }
      end
      processor = Sidekiq::Processor.new(embed_config.default_capsule)

      # Processor#process swallows Sidekiq::Shutdown and leaves the job for hard_shutdown.
      expect do
        processor.send(:process, unit_of_work.new(Sidekiq.dump_json(job.merge('retry_count' => 12)), 'default'))
      end.not_to raise_error

      expect(commands('zadd', 'dead').size).to eq(1)
      expect(commands('set').pluck(1)).to eq(['bob:job_alert:BobAlertSpecFailingJob'])
      expect(commands('del')).to be_empty
      expect(queued_alert_payloads).to be_empty
      expect(acknowledged).to be_empty
      expect(Rails.logger).not_to have_received(:error).with(/\ABobJobAlert:/)
    end

    it 'leaves a BobJobAlertJob interrupted by Sidekiq::Shutdown unacknowledged, with no Dead entry or alert' do
      allow_any_instance_of(Mail::Message).to receive(:deliver!).and_raise(Sidekiq::Shutdown)
      allow(Rails.logger).to receive(:error)
      acknowledged = []
      unit_of_work = Struct.new(:job, :queue_name) do
        define_method(:acknowledge) { acknowledged << job }
      end
      processor = Sidekiq::Processor.new(embed_config.default_capsule)
      alert_job = { 'class' => 'BobJobAlertJob', 'queue' => 'bob_alerts', 'jid' => 'alert1', 'retry' => false,
                    'args' => [{ 'status' => 'dead', 'job_class' => 'SendSubmitterInvitationEmailJob',
                                 'queue' => 'default', 'error_class' => 'ArgumentError' }] }

      expect do
        processor.send(:process, unit_of_work.new(Sidekiq.dump_json(alert_job), 'bob_alerts'))
      end.not_to raise_error

      expect(acknowledged).to be_empty
      expect(commands('zadd')).to be_empty
      expect(commands('set')).to be_empty
      expect(queued_alert_payloads).to be_empty
      expect(deliveries).to be_empty
      expect(Rails.logger).not_to have_received(:error).with(/\ABobJobAlert:/)
    end

    it 'queues no alert and takes no claim when the alert job itself fails' do
      allow_any_instance_of(BobJobAlertJob).to receive(:perform).and_raise(Net::ReadTimeout)

      run_job({ 'class' => 'BobJobAlertJob', 'queue' => 'bob_alerts', 'jid' => 'alert1', 'retry' => false,
                'args' => [{ 'status' => 'dead', 'job_class' => 'SendSubmitterInvitationEmailJob' }] },
              Net::ReadTimeout)

      expect(queued_alert_payloads).to be_empty
      expect(commands('set')).to be_empty
      expect(commands('zadd')).to be_empty
    end
  end
end
