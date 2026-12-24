# frozen_string_literal: true

module BobBackup
  # Makes the copy for a claimed run: database.dump.age, files.tar.age and, last,
  # manifest.json.age, under <month>/<run id>/. A folder without a manifest is not a
  # complete copy.
  class Runner
    BEAT = 60
    PART = 16 * 1024 * 1024

    def initialize(run, settings:, store:)
      @run = run
      @recipient = settings.recipient
      @store = store
      @files = Files.new
      @sent = @moved = @reported = 0
    end

    # Always ends the run, also when Sidekiq shuts down in the middle of it.
    def call
      reason = 'interrupted'

      with_heartbeat { copy }

      reason = nil
      Rails.logger.info("BobBackup: copy #{@run.month} succeeded")
    rescue Lost
      reason = nil
      Rails.logger.error('BobBackup: run stopped, it was ended by the check')
    rescue Failed => e
      reason = e.reason
    rescue StandardError, ScriptError => e
      reason = 'error'
      BobBackup.log_error('run failed', e)
    ensure
      fail_run(reason) if reason
    end

    private

    def copy
      Files.check_storage!
      @store.check_lock!

      send_database
      send_files
      send_manifest

      totals = { bytes: @sent, files_count: @files.copied, missing_count: @files.missing.size,
                 damaged_count: @files.damaged.size }

      raise Lost unless @run.succeed(totals)
    end

    def send_database
      Database.with_snapshot do |env, command, row_counts|
        @snapshot_at = Time.current
        @row_counts = row_counts

        send_object('database.dump.age') { |stream| stream.from_program('dump_failed', env, command) }
      end
    end

    def send_files
      send_object('files.tar.age') { |stream| stream.from_block('files_failed') { |io| @files.write(io) } }
    end

    def send_manifest
      text = JSON.pretty_generate(manifest)

      send_object('manifest.json.age') { |stream| stream.from_block('manifest_failed') { |io| io.write(text) } }
    end

    def manifest
      {
        app_version: Docuseal.version,
        month: @run.month,
        run_id: @run.id,
        started_at: @run.started_at.utc.iso8601,
        database_read_at: @snapshot_at.utc.iso8601,
        finished_at: Time.now.utc.iso8601,
        database: { rows: @row_counts },
        files: { count: @files.copied, bytes: @files.bytes, missing_ids: @files.missing.map(&:id),
                 damaged_ids: @files.damaged.map(&:id) }
      }
    end

    # The object is completed only after every program and the writer ended well and the run
    # is still ours. In every other case the upload is aborted and no object exists.
    def send_object(name)
      raise Lost if @lost

      @stream = EncryptedStream.new(@recipient)
      yield @stream
      upload = @store.start("#{@run.month}/#{@run.id}/#{name}")

      while (part = @stream.read_part(PART) { |size| @moved += size })
        raise Lost if @lost

        upload.write(part)
        @moved += part.bytesize
        @sent += part.bytesize
      end

      raise Lost if @lost

      @stream.finish!

      raise Lost unless @run.mark_sent

      upload.complete
      upload = nil
    ensure
      @stream&.close
      upload&.abort
    end

    # A run whose bytes don't move gets no heartbeat, so the check can end it.
    def with_heartbeat
      done = Queue.new
      thread = Thread.new { beat until done.pop(timeout: BEAT) }

      yield
    ensure
      done << true
      thread&.join(5)
    end

    def beat
      moved = @moved
      ours = moved > @reported ? @run.beat : @run.claimed.exists?
      @reported = moved

      return if ours

      @lost = true
      @stream&.stop_programs
    rescue StandardError => e
      BobBackup.log_error('heartbeat failed', e)
    end

    # If this can't be saved, the next check ends the run as stalled.
    def fail_run(reason)
      Rails.logger.error("BobBackup: copy #{@run.month} failed: #{reason}")
      @run.fail_with(reason)
    rescue StandardError => e
      BobBackup.log_error('failure not saved', e)
    end
  end
end
