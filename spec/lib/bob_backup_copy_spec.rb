# frozen_string_literal: true

require 'open3'
require 'rubygems/package'

# The real pg_dump and age against the real test database; only the bucket is a stand-in.
# pg_dump reads committed rows, so nothing here rolls back and it cleans up after itself.
RSpec.describe BobBackup, :backup do
  self.use_transactional_tests = false

  let(:bucket) { BackupBucket.new }
  let(:run) { BobBackupRun.sole }
  let(:folder) { "#{run.month}/#{run.id}" }
  let(:logged) { [] }
  let(:programs) { Dir.mktmpdir }

  around do |example|
    env = backup_env('PATH' => "#{programs}:#{ENV.fetch('PATH')}")

    travel_to(Time.utc(2027, 3, 10, 12)) { with_env(env) { example.run } }
  end

  before do
    clear_everything
    stub_request(:any, %r{\Ahttps://example-bucket\.s3\.us-west-2\.amazonaws\.com/}).to_return { |request| bucket.answer(request) }

    %i[info error].each { |level| allow(Rails.logger).to receive(level) { |line| logged << line.to_s } }
  end

  after do
    clear_everything
    FileUtils.rm_rf(programs)
  end

  def clear_everything
    ActiveStorage::Blob.update_all(service_name: 'test')
    ActiveStorage::Blob.find_each { |blob| [blob.delete, blob.destroy!] }
    BobBackupRun.delete_all
  end

  def store_file(content = SecureRandom.bytes(3000))
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(content), filename: 'example.pdf')
  end

  def path_of(blob)
    blob.service.path_for(blob.key)
  end

  # Puts a shell script in front of the real program. The real one is "$REAL".
  def replace_program(name, script)
    real = `which #{name}`.strip

    File.write("#{programs}/#{name}", "#!/bin/sh\nREAL=#{real}\n#{script}\n", perm: 0o755)
  end

  def decrypt(name)
    output, status = Open3.capture2('age', '--decrypt', '-i', BackupHelper::KEY_FILE,
                                    stdin_data: bucket.objects.fetch("#{folder}/#{name}"), binmode: true)
    raise 'not decrypted' unless status.success?

    output
  end

  def manifest
    JSON.parse(decrypt('manifest.json.age'))
  end

  # Later entries replace earlier ones, as they do when the tar is unpacked.
  def unpacked_files
    Gem::Package::TarReader.new(StringIO.new(decrypt('files.tar.age'))).to_h { |file| [file.full_name, file.read] }
  end

  # What a database restart does to the app: every connection it has open is dead.
  def drop_connections
    pool = ActiveRecord::Base.connection_pool
    own = pool.checkout
    own.execute('SELECT pg_terminate_backend(pid, 5000) FROM pg_stat_activity ' \
                'WHERE datname = current_database() AND pid <> pg_backend_pid()')
  ensure
    pool.remove(own)
    own.disconnect!
  end

  def running_programs
    Dir['/proc/[0-9]*'].count do |process|
      File.read("#{process}/status")[/^PPid:\s+(\d+)/, 1].to_i == Process.pid &&
        File.read("#{process}/cmdline").match?(/pg_dump|age|sleep/)
    rescue Errno::ENOENT, Errno::ESRCH
      false
    end
  end

  def expect_failure(reason, completed: [])
    expect(run).to have_attributes(state: 'failed', reason:, finished_at: be_present)
    expect(bucket.objects.keys).to eq(completed.map { |name| "#{folder}/#{name}" })
    expect(running_programs).to eq(0)
    expect(BobBackup::Notices::REASONS).to have_key(reason)
  end

  describe 'a copy that works' do
    let!(:blobs) { Array.new(3) { store_file } }

    it 'stores the database, the files and then the manifest, which open with the private key' do
      described_class.perform

      expect(run).to have_attributes(state: 'succeeded', reason: nil, files_count: 3, missing_count: 0,
                                     damaged_count: 0, bytes: bucket.objects.values.sum(&:bytesize))
      expect(bucket.objects.keys).to eq(%w[database.dump.age files.tar.age manifest.json.age]
                                          .map { |name| "2027-03/#{run.id}/#{name}" })

      tables, status = Open3.capture2('pg_restore', '--list', stdin_data: decrypt('database.dump.age'), binmode: true)
      expect(status).to be_success
      expect(tables).to include('TABLE DATA public active_storage_blobs', 'TABLE DATA public users')

      root = "#{ActiveStorage::Blob.service.root}/"
      expect(unpacked_files).to eq(blobs.to_h { |blob| [path_of(blob).delete_prefix(root), blob.download] })

      expect(manifest).to include('app_version' => Docuseal.version, 'month' => '2027-03', 'run_id' => run.id,
                                  'started_at' => '2027-03-10T12:00:00Z')
      expect(manifest['files']).to eq('count' => 3, 'bytes' => 9000, 'missing_ids' => [], 'damaged_ids' => [])
      expect(manifest['database']['rows'])
        .to include('public.active_storage_blobs' => 3, 'public.bob_backup_runs' => 1, 'public.users' => User.count)
    end

    it 'reads the lock first and marks the run sent just before the first object is completed' do
      sent = Hash.new { |hash, call| hash[call] = [] }
      %i[start part complete].each { |call| bucket.on(call) { sent[call] << BobBackupRun.sole.sent_at.present? } }

      described_class.perform

      expect(bucket.calls).to eq([:lock_settings] + (%i[start part complete] * 3))
      expect(sent[:start].first(1) + sent[:part].first(1) + sent[:complete].first(1)).to eq([false, false, true])
    end

    it 'counts rows and dumps from one snapshot' do
      allow(BobBackup::Database).to receive(:row_counts).and_wrap_original do |original, *args|
        original.call(*args).tap { Thread.new { store_file }.join }
      end

      described_class.perform

      data, = Open3.capture2('pg_restore', '--data-only', '--table=active_storage_blobs', '--file=-',
                             stdin_data: decrypt('database.dump.age'), binmode: true)

      expect(ActiveStorage::Blob.count).to eq(4)
      expect(manifest['database']['rows']['public.active_storage_blobs']).to eq(3)
      expect(data.scan('example.pdf').size).to eq(3)
      expect(manifest['files']['count']).to eq(4)
    end

    it 'sends in parts of a fixed size, the first ones before everything has been read' do
      stub_const('BobBackup::Runner::PART', 50_000)
      big = store_file(SecureRandom.bytes(2_000_000))
      read = 0
      read_at_first_part = nil
      allow_any_instance_of(BobBackup::Files).to receive(:copy).and_wrap_original do |original, file, *args|
        original.call(file, *args).tap { read += 1 }
      end
      store_file
      bucket.on(:part) { |key| read_at_first_part ||= read if key.include?('files.tar') }

      described_class.perform

      expect(bucket.part_sizes.max).to eq(50_000)
      expect(read_at_first_part).to be <= 3
      expect(unpacked_files.values).to include(big.download)
    end

    it 'runs the programs without secrets in the command line and with only what they need' do
      %w[pg_dump age].each do |name|
        replace_program(name, %(echo "$@" > #{programs}/#{name}.args; env > #{programs}/#{name}.env; exec "$REAL" "$@"))
      end

      described_class.perform

      expect(run.state).to eq('succeeded')
      expect(File.read("#{programs}/age.args")).to eq("--encrypt --recipient #{BackupHelper.public_key}\n")
      expect(File.read("#{programs}/pg_dump.args"))
        .to match(/\A--format=custom --no-password --snapshot=[\w-]+ --lock-wait-timeout=5min\n\z/)

      names = %w[pg_dump age].map do |name|
        File.read("#{programs}/#{name}.env").scan(/^(\w+)=/).flatten - %w[PWD SHLVL _] # The shell's own.
      end
      expect(names.first).to include('PGPASSWORD', 'PGDATABASE')
      expect(names.first - BobBackup::Database::ENV_NAMES.values).to eq(['PATH'])
      expect(names.last).to eq(['PATH'])
    end

    it 'keeps what the programs print out of the output of the app' do
      %w[pg_dump age].each { |name| replace_program(name, 'echo example-secret >&2; exec "$REAL" "$@"') }

      expect { described_class.perform }.not_to output(/example-secret/).to_stderr_from_any_process
      expect(run.state).to eq('succeeded')
    end

    it 'sends only to the Amazon host, whatever endpoint the AWS settings of the app name' do
      other_hosts = []
      stub_request(:any, /other-store/).to_return do |request|
        other_hosts << request.uri.host
        bucket.answer(request)
      end

      with_env('AWS_ENDPOINT_URL' => 'https://other-store.example.com',
               'AWS_ENDPOINT_URL_S3' => 'https://s3.other-store.example.com') { described_class.perform }

      expect(run.state).to eq('succeeded')
      expect(bucket.objects.size).to eq(3)
      expect(other_hosts).to be_empty
    end

    # The answer is the one the SDK looks for (s3_signer.rb in aws-sdk-s3 1.218.0, read on 2026-12-24).
    it 'prints nothing about the bucket when the region is wrong' do
      wrong = stub_request(:any, /us-east-2/)
              .to_return(status: 400, headers: { 'x-amz-bucket-region' => 'us-west-2' })

      expect { with_env('BOB_BACKUP_REGION' => 'us-east-2') { described_class.perform } }
        .not_to output(/example-bucket/).to_stderr_from_any_process
      expect(wrong).to have_been_requested
      expect(run.state).to eq('succeeded')
    ensure
      Aws::S3.bucket_region_cache.clear
    end

    # In a thread of its own, as in Sidekiq, so it starts without a connection. Rails trusts a
    # connection used in the last 2 seconds without a look, and a real upload takes longer.
    it 'goes on after a database restart while the files and the manifest are sent' do
      allow_any_instance_of(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
        .to receive(:verify_timeout).and_return(0)
      bucket.on(:part) { |key| drop_connections unless key.include?('database.dump') }

      Thread.new { described_class.perform }.join

      expect(run).to have_attributes(state: 'succeeded', reason: nil)
      expect(bucket.objects.size).to eq(3)
    end
  end

  describe 'a program or step that fails' do
    before { store_file }

    it 'fails and aborts when pg_dump fails after writing most of its output' do
      replace_program('pg_dump', '"$REAL" "$@" | head -c 5000; exit 1')

      described_class.perform

      expect_failure('dump_failed')
      expect(bucket.aborted).to eq(["#{folder}/database.dump.age"])
      expect(run.sent_at).to be_nil
    end

    it 'fails and aborts when age fails after writing its output' do
      replace_program('age', '"$REAL" "$@"; exit 1')

      described_class.perform

      expect_failure('encrypt_failed')
      expect(bucket.aborted).to eq(["#{folder}/database.dump.age"])
    end

    it 'fails when a program is not there' do
      File.write("#{programs}/age", '')
      with_env('PATH' => programs) { described_class.perform }

      expect_failure('encrypt_failed')
    end

    it 'fails and aborts the files when one of them cannot be read' do
      blob = store_file
      File.delete(path_of(blob))
      Dir.mkdir(path_of(blob))

      described_class.perform

      expect_failure('files_failed', completed: ['database.dump.age'])
      expect(bucket.aborted).to eq(["#{folder}/files.tar.age"])
    ensure
      Dir.rmdir(path_of(blob))
    end

    it 'fails when the store refuses a part or the end of an upload' do
      %i[part complete].each do |call|
        BobBackupRun.delete_all
        bucket.refuse = call

        described_class.perform

        run = BobBackupRun.sole
        expect(run).to have_attributes(state: 'failed', reason: 'upload_failed')
        expect(run.sent_at.present?).to be(call == :complete)
        expect(bucket.aborted.last).to eq("#{run.month}/#{run.id}/database.dump.age")
      end

      expect(bucket.objects).to be_empty
    end

    it 'fails when no output comes for too long, and ends the program' do
      stub_const('BobBackup::EncryptedStream::QUIET_LIMIT', 0.3)
      replace_program('pg_dump', 'exec /bin/sleep 60')

      described_class.perform

      expect_failure('no_output')
      expect(bucket.aborted.size).to eq(1)
    end

    it 'gives a call to the store a time limit' do
      stub_const('BobBackup::S3Store::CALL_LIMIT', 0.2)
      bucket.on(:part) { sleep 30 }

      described_class.perform

      expect_failure('upload_failed')
    end

    it 'never raises, queues nothing and logs only class names, so no secret gets out' do
      with_env('BOB_ALERT_EMAIL' => 'alerts@example.com') do
        bucket.refuse = :start
        expect { BobBackupJob.new.perform }.not_to raise_error

        BobBackupRun.delete_all
        allow(BobBackup::Files).to receive(:check_storage!).and_raise('example-secret')
        expect { BobBackupJob.new.perform }.not_to raise_error
        expect(run).to have_attributes(state: 'failed', reason: 'error')

        allow(BobBackupRun).to receive(:claim).and_raise(ActiveRecord::ConnectionNotEstablished, 'example-secret')
        expect { BobBackupJob.new.perform }.not_to raise_error
      end

      expect(logged.join("\n")).to include('BobBackup: S3 call failed (Aws::S3::Errors::AccessDenied)',
                                           'BobBackup: run failed (RuntimeError)',
                                           'BobBackup: run not started (ActiveRecord::ConnectionNotEstablished)')
      expect(logged.join("\n")).not_to match(/example-/)
      expect(BobJobAlertJob.jobs).to be_empty
    end
  end

  describe 'checks before anything is sent' do
    def lock(enabled: 'Enabled', mode: 'COMPLIANCE', time: '<Days>365</Days>')
      "<ObjectLockEnabled>#{enabled}</ObjectLockEnabled><Rule><DefaultRetention><Mode>#{mode}</Mode>#{time}" \
        '</DefaultRetention></Rule>'
    end

    it 'stops when the bucket does not lock new objects for a year in compliance mode' do
      [nil, '<ObjectLockEnabled>Enabled</ObjectLockEnabled>', lock(enabled: ''), lock(mode: 'GOVERNANCE'),
       lock(time: '<Days>364</Days>'), lock(time: '<Years>0</Years>')].each do |settings|
        BobBackupRun.delete_all
        bucket.lock = settings

        described_class.perform

        expect(BobBackupRun.sole).to have_attributes(state: 'failed', reason: 'lock_missing', sent_at: nil)
      end

      expect(bucket.calls.uniq).to eq([:lock_settings])
    end

    it 'accepts a lock given in years' do
      bucket.lock = lock(time: '<Years>1</Years>')

      described_class.perform

      expect(run.state).to eq('succeeded')
    end

    it 'stops when the store refuses the login' do
      bucket.refuse = :lock_settings

      described_class.perform

      expect_failure('storage_refused')
    end

    it 'stops when files are, or some file is, somewhere other than the local disk' do
      store_file.update_columns(service_name: 'aws_s3')
      described_class.perform
      expect_failure('unsupported_storage')

      ActiveStorage::Blob.update_all(service_name: 'test')
      BobBackupRun.delete_all
      allow(ActiveStorage::Blob).to receive(:service).and_return(Struct.new(:name).new(:test))
      described_class.perform
      expect(BobBackupRun.sole.reason).to eq('unsupported_storage')

      expect(bucket.calls).to be_empty
    end

    it 'does nothing while the settings are off or half set' do
      [BobBackup::Settings::NAMES.index_with { nil }, { 'BOB_BACKUP_BUCKET' => nil }].each do |changes|
        with_env(changes) { described_class.perform }
      end

      expect(BobBackupRun.count).to eq(0)
      expect(bucket.calls).to be_empty
    end
  end

  describe 'files with problems' do
    it 'copies the rest and lists missing and damaged files' do
      blobs = Array.new(20) { store_file }
      File.delete(path_of(blobs[0]))
      File.write(path_of(blobs[1]), 'x' * 3000)
      File.write(path_of(blobs[2]), 'short')
      blobs[2].update_columns(checksum: nil) # Then only its size can tell.

      described_class.perform

      expect(run).to have_attributes(state: 'succeeded', files_count: 19, missing_count: 1, damaged_count: 2)
      expect(manifest['files']).to include('missing_ids' => [blobs[0].id], 'damaged_ids' => [blobs[1].id, blobs[2].id])
      expect(unpacked_files.values).to include('short', blobs[3].download)
    end

    it 'looks again: a deleted document does not count, and a file that was still arriving is added' do
      deleted, late, partial = blobs = Array.new(3) { store_file }
      contents = blobs.map(&:download)
      [deleted, late].each { |blob| File.delete(path_of(blob)) }
      File.write(path_of(partial), 'part')

      allow_any_instance_of(BobBackup::Files).to receive(:look_again).and_wrap_original do |original, *args|
        deleted.destroy!
        File.binwrite(path_of(late), contents[1])
        File.binwrite(path_of(partial), contents[2])
        original.call(*args)
      end

      described_class.perform

      expect(run).to have_attributes(state: 'succeeded', files_count: 2, missing_count: 0, damaged_count: 0)
      expect(unpacked_files.values).to match_array(contents[1..])
    end

    it 'fails when more than a tenth of the files are missing' do
      blobs = Array.new(20) { store_file }
      blobs.first(2).each { |blob| File.delete(path_of(blob)) }
      described_class.perform
      expect(run.state).to eq('succeeded')

      BobBackupRun.delete_all
      bucket.objects.clear
      File.delete(path_of(blobs[2]))
      described_class.perform

      failed = BobBackupRun.sole
      expect(failed).to have_attributes(state: 'failed', reason: 'files_missing')
      expect(bucket.objects.keys).to eq(["2027-03/#{failed.id}/database.dump.age"])
    end
  end

  describe 'a run that is ended from outside' do
    before { store_file }

    def end_run(reason)
      BobBackupRun.running.update_all(state: 'failed', reason:, finished_at: Time.current)
    end

    it 'completes nothing and stays failed when the check ended it during an upload' do
      bucket.on(:part) { end_run('stalled') }

      described_class.perform

      expect_failure('stalled')
      expect(bucket.calls).to eq(%i[lock_settings start part abort])
    end

    it 'cannot succeed when the check ended it at the very end' do
      count = 0
      bucket.on(:complete) do
        count += 1
        end_run('timed_out') if count == 3
      end

      described_class.perform

      expect(run).to have_attributes(state: 'failed', reason: 'timed_out')
      expect(logged.last).to eq('BobBackup: run stopped, it was ended by the check')
    end

    it 'has its programs ended by the next heartbeat' do
      stub_const('BobBackup::Runner::BEAT', 0.05)
      replace_program('pg_dump', 'exec /bin/sleep 60')
      worker = Thread.new { described_class.perform }
      wait_until { bucket.calls.include?(:start) }

      end_run('timed_out')

      expect(worker.join(5)).to eq(worker)
      expect_failure('timed_out')
      expect(bucket.calls).not_to include(:complete)
    end

    it 'is ended as interrupted, with its programs, when Sidekiq shuts down, and Sidekiq is told' do
      require 'sidekiq/processor'
      replace_program('pg_dump', 'exec /bin/sleep 60')
      worker = Thread.new do
        Thread.current.report_on_exception = false
        BobBackupJob.new.perform
      end
      wait_until { bucket.calls.include?(:start) }

      worker.raise(Sidekiq::Shutdown)

      expect { worker.join(5) }.to raise_error(Sidekiq::Shutdown)
      expect_failure('interrupted')
    end

    it 'leaves a run alone when the same job is delivered again in the middle of it' do
      second = nil
      bucket.on(:part) { second ||= Thread.new { described_class.perform }.join.value.inspect }

      described_class.perform

      expect(second).to eq('nil')
      expect(run.state).to eq('succeeded')
      expect(bucket.calls.count(:lock_settings)).to eq(1)
    end
  end

  it 'writes a heartbeat only when bytes have moved since the last one' do
    stub_const('BobBackup::Runner::BEAT', 0.05)
    replace_program('pg_dump', <<~SH)
      while [ ! -e #{programs}/stop ]; do head -c 100000 /dev/zero; /bin/sleep 0.05; done
      exec /bin/sleep 60
    SH
    travel_back
    worker = Thread.new { described_class.perform }

    wait_until { BobBackupRun.first&.then { |run| run.heartbeat_at > run.started_at + 0.2 } }
    FileUtils.touch("#{programs}/stop")
    sleep 0.5 # Long enough for ten heartbeats, if they didn't need bytes.
    last = run.heartbeat_at
    sleep 0.5

    expect(run.reload.heartbeat_at).to eq(last)
  ensure
    BobBackupRun.running.update_all(state: 'failed')
    worker&.join
  end
end
