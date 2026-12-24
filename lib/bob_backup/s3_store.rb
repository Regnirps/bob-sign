# frozen_string_literal: true

module BobBackup
  # Sends objects to the backup bucket. It can only add: the calls here are reading the
  # bucket's lock settings and the four steps of an upload. Every part carries its SHA-256,
  # which S3 checks. Any error becomes a reason code, because the original may name the
  # bucket or the login.
  class S3Store
    CALL_LIMIT = 10.minutes.to_i
    MIN_LOCK_DAYS = 365

    def initialize(settings)
      @settings = settings
    end

    # Objects can't be deleted early only if the bucket itself locks them on arrival.
    def check_lock!
      lock = call('storage_refused') { client.get_object_lock_configuration(bucket: @settings.bucket) }
             .object_lock_configuration
      retention = lock&.rule&.default_retention

      return if lock&.object_lock_enabled == 'Enabled' && retention&.mode == 'COMPLIANCE' &&
                (retention.days.to_i >= MIN_LOCK_DAYS || retention.years.to_i >= 1)

      raise Failed, 'lock_missing'
    end

    def start(key)
      target = { bucket: @settings.bucket, key: }
      id = call { client.create_multipart_upload(**target, checksum_algorithm: 'SHA256') }.upload_id

      Upload.new(self, target.merge(upload_id: id))
    end

    # One call to S3, retries included, never takes longer than CALL_LIMIT.
    def call(reason = 'upload_failed', &)
      Timeout.timeout(CALL_LIMIT, &)
    rescue StandardError, ScriptError => e
      raise Failed, 'lock_missing' if e.class.name.end_with?('::ObjectLockConfigurationNotFoundError')

      BobBackup.log_error('S3 call failed', e)

      raise Failed, reason
    end

    # The app's own AWS_* settings are for its file storage and are not used here. The logger
    # throws everything away: with none, the SDK prints a warning that names the bucket when
    # the region is wrong.
    def client
      @client ||= begin
        require 'aws-sdk-s3'

        Aws::S3::Client.new(
          region: @settings.region,
          credentials: Aws::Credentials.new(@settings.access_key_id, @settings.secret_access_key),
          ignore_configured_endpoint_urls: true,
          http_open_timeout: 15,
          http_read_timeout: 60,
          logger: Logger.new(nil)
        )
      end
    end

    def inspect
      '#<BobBackup::S3Store>'
    end

    # An object that doesn't exist until complete is called.
    class Upload
      def initialize(store, target)
        @store = store
        @target = target
        @parts = []
      end

      def write(data)
        part = { part_number: @parts.size + 1, checksum_sha256: Digest::SHA256.base64digest(data) }
        etag = @store.call { @store.client.upload_part(**@target, **part, body: data) }.etag

        @parts << part.merge(etag:)
      end

      def complete
        @store.call { @store.client.complete_multipart_upload(**@target, multipart_upload: { parts: @parts }) }
      end

      def abort
        @store.call { @store.client.abort_multipart_upload(**@target) }
      rescue Failed
        nil # The bucket's own rule clears unfinished uploads.
      end
    end
  end
end
