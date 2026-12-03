# frozen_string_literal: true

RSpec.describe BobJobAlert do
  let(:alert_email) { 'alerts@example.com' }
  let(:redis_commands) { [] }
  let(:redis_keys) { {} }
  let(:deliveries) { ActionMailer::Base.deliveries }
  let(:exception) { ArgumentError.new('550 mailbox jane.signer@example.com unavailable for Jane Signer') }
  let(:invitation_job) do
    {
      'class' => 'SendSubmitterInvitationEmailJob',
      'queue' => 'default',
      'args' => [{ 'submitter_id' => 42 }],
      'jid' => 'abc123',
      'retry_count' => 12,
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
    connection = Object.new
    connection.define_singleton_method(:call) do |*command|
      commands << command
      _set, key, value = command

      next nil if keys.key?(key)

      keys[key] = value
      'OK'
    end

    allow(Sidekiq).to receive(:redis).and_yield(connection)
  end

  describe 'sent' do
    it 'emails the job class, queue, error class and submitter id as plain text when a job dies' do
      expect(described_class.job_died(invitation_job, exception)).to be(true)

      expect(deliveries.size).to eq(1)

      mail = deliveries.first

      expect(mail.to).to eq([alert_email])
      expect(mail.subject).to eq('bob-sign background job dead: SendSubmitterInvitationEmailJob')
      expect(mail.mime_type).to eq('text/plain')
      expect(mail.html_part).to be_nil
      expect(mail.body.to_s).to eq(<<~TEXT)
        A background job on bob-sign has failed.

        Status: dead, no retries left (see Dead on the /jobs page)
        Job class: SendSubmitterInvitationEmailJob
        Queue: default
        Error class: ArgumentError
        Submitter id: 42

        The error message is left out because it can contain personal data; the /jobs page shows it.
        Other failures of this job class are not emailed for the next hour.
      TEXT
    end

    it 'never includes the error message, signer email or signer name' do
      described_class.job_died(invitation_job, exception)

      text = deliveries.first.to_s

      expect(text).not_to include('jane.signer@example.com')
      expect(text).not_to include('Jane Signer')
      expect(text).not_to include('mailbox')
      expect(text).not_to include('abc123')
    end

    it 'leaves the id lines out when the job has no submission or submitter id' do
      job = { 'class' => 'ReindexAllSearchEntriesJob', 'queue' => 'default', 'args' => [] }

      described_class.job_died(job, RuntimeError.new('boom'))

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

      expect(deliveries.first.body.to_s).to include("Submission id: 5\nSubmitter id: 9\n")
    end

    it 'uses the stored error class and "unknown" for odd names when no exception is given' do
      job = { 'class' => 'Bad class name <jane@example.com>', 'queue' => 'default', 'args' => [],
              'error_class' => 'Net::SMTPFatalError' }

      described_class.job_died(job, nil)

      body = deliveries.first.body.to_s

      expect(body).to include("Job class: unknown\nQueue: default\nError class: Net::SMTPFatalError\n")
      expect(body).not_to include('jane@example.com')
    end

    it 'sends a retrying alert when the failure brings retry_count to 3' do
      job = invitation_job.merge('retry_count' => 2)

      result = described_class.job_failed(exception, { context: 'Job raised exception', job: })

      expect(result).to be(true)
      expect(deliveries.size).to eq(1)
      expect(deliveries.first.subject).to eq('bob-sign background job failing: SendSubmitterInvitationEmailJob')
      expect(deliveries.first.body.to_s).to include(
        'Status: failed 4 times and is still retrying (retry_count 3; see Retries on the /jobs page)'
      )
    end

    it 'does not send a retrying alert at any other retry_count or for other error contexts' do
      results = [nil, 0, 1, 3, 12].map do |count|
        job = count.nil? ? invitation_job.except('retry_count') : invitation_job.merge('retry_count' => count)

        described_class.job_failed(exception, { context: 'Job raised exception', job: })
      end

      expect(results).to eq([false] * 5)

      job = invitation_job.merge('retry_count' => 2)

      expect(described_class.job_failed(exception, { context: 'Error calling death handler', job: })).to be(false)
      expect(described_class.job_failed(exception, { context: 'Job raised exception' })).to be(false)
      expect(described_class.job_failed(exception, nil)).to be(false)
      expect(deliveries).to be_empty
    end
  end

  describe 'rate-limited' do
    it 'sends one email per job class per hour, using a Redis key set with NX and a one-hour expiry' do
      described_class.job_died(invitation_job, exception)
      described_class.job_died(invitation_job.merge('args' => [{ 'submitter_id' => 43 }]), exception)
      described_class.job_failed(exception, { context: 'Job raised exception',
                                              job: invitation_job.merge('retry_count' => 2) })

      expect(deliveries.size).to eq(1)
      expect(redis_commands.first)
        .to eq(['SET', 'bob:job_alert:SendSubmitterInvitationEmailJob', '1', 'NX', 'EX', 3600])
    end

    it 'still sends for a different job class inside the same hour' do
      described_class.job_died(invitation_job, exception)
      described_class.job_died(invitation_job.merge('class' => 'ProcessSubmitterCompletionJob'), exception)

      expect(deliveries.map(&:subject)).to eq([
                                                'bob-sign background job dead: SendSubmitterInvitationEmailJob',
                                                'bob-sign background job dead: ProcessSubmitterCompletionJob'
                                              ])
    end

    it 'sends again once the hour key has expired' do
      described_class.job_died(invitation_job, exception)
      redis_keys.clear
      described_class.job_died(invitation_job, exception)

      expect(deliveries.size).to eq(2)
    end

    it 'falls back to Rails.cache when Redis cannot be reached, still one email per hour' do
      allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      expect(described_class.job_died(invitation_job, exception)).to be(true)
      expect(described_class.job_died(invitation_job, exception)).to be(false)

      expect(deliveries.size).to eq(1)
    end
  end

  describe 'unset variable' do
    it 'does nothing, and uses no rate-limit slot, when BOB_ALERT_EMAIL is unset' do
      ENV.delete('BOB_ALERT_EMAIL')

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(described_class.job_failed(exception, { context: 'Job raised exception',
                                                     job: invitation_job.merge('retry_count' => 2) })).to be(false)

      expect(deliveries).to be_empty
      expect(Sidekiq).not_to have_received(:redis)
    end

    it 'does nothing when BOB_ALERT_EMAIL is blank' do
      ENV['BOB_ALERT_EMAIL'] = '  '

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(deliveries).to be_empty
    end
  end

  describe 'mailer failure' do
    it 'returns false without raising when delivery fails' do
      allow_any_instance_of(Mail::Message).to receive(:deliver!).and_raise(Net::ReadTimeout)
      allow(Rails.logger).to receive(:error)

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(Rails.logger).to have_received(:error).with('BobJobAlert: alert not sent (Net::ReadTimeout)')
    end

    it 'keeps the hour claim after a failed send, so a second failure in the hour sends nothing' do
      attempts = 0
      allow_any_instance_of(Mail::Message).to receive(:deliver!).and_wrap_original do |original, *args|
        attempts += 1
        raise Net::ReadTimeout if attempts == 1

        original.call(*args)
      end

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(described_class.job_died(invitation_job, exception)).to be(false)

      expect(attempts).to eq(1)
      expect(deliveries).to be_empty
      expect(redis_keys).to have_key('bob:job_alert:SendSubmitterInvitationEmailJob')
    end

    it 'returns false without raising when building the email fails' do
      allow(BobAlertMailer).to receive(:job_failure).and_raise(KeyError, 'SMTP_FROM')

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(described_class.job_failed(exception, { context: 'Job raised exception',
                                                     job: invitation_job.merge('retry_count' => 2,
                                                                               'class' => 'OtherJob') }))
        .to be(false)
    end

    it 'returns false without raising when both Redis and the cache fail' do
      allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
      allow(Rails.cache).to receive(:write).and_raise(IOError)

      expect(described_class.job_died(invitation_job, exception)).to be(false)
      expect(deliveries).to be_empty
    end
  end

  describe 'Sidekiq hooks' do
    let(:config) { Sidekiq::Config.new }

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

    it 'emails from the death handler and from the error handler at retry_count 3' do
      load_initializer

      config.death_handlers.last.call(invitation_job, exception)
      config.error_handlers.last.call(exception, { context: 'Job raised exception',
                                                   job: invitation_job.merge('class' => 'OtherJob',
                                                                             'retry_count' => 2) }, config)

      expect(deliveries.map(&:subject)).to eq(['bob-sign background job dead: SendSubmitterInvitationEmailJob',
                                               'bob-sign background job failing: OtherJob'])
    end

    it 'does not raise from either handler when the alert fails' do
      load_initializer
      allow(BobAlertMailer).to receive(:job_failure).and_raise(StandardError)

      expect { config.death_handlers.last.call(invitation_job, exception) }.not_to raise_error
      expect do
        config.error_handlers.last.call(exception, { context: 'Job raised exception',
                                                     job: invitation_job.merge('retry_count' => 2) }, config)
      end.not_to raise_error
    end
  end
end
