# frozen_string_literal: true

require 'rubygems/package'
require 'active_storage/service/disk_service'

module BobBackup
  # The files part of a copy: a tar of every file active_storage_blobs lists, under the
  # same paths as on the disk. Files that are missing or don't match their checksum are
  # noted and don't stop it.
  class Files
    BATCH = 500
    CHUNK = 64 * 1024

    attr_reader :copied, :bytes, :missing, :damaged

    def self.check_storage!
      names = ActiveStorage::Blob.distinct.pluck(:service_name) | [ActiveStorage::Blob.service.name.to_s]

      raise Failed, 'unsupported_storage' unless names.all? { |name| disk?(name) }
    end

    # A service that is not in the settings any more, or can't be set up, is not the disk.
    def self.disk?(name)
      ActiveStorage::Blob.services.fetch(name).instance_of?(ActiveStorage::Service::DiskService)
    rescue StandardError, LoadError
      false
    end

    def initialize
      @listed = @copied = @bytes = 0
      @missing = []
      @damaged = []
    end

    def write(io)
      tar = Gem::Package::TarWriter.new(io)

      each_blob do |blob|
        @listed += 1
        note(blob, add(tar, blob))
      end

      look_again(tar)

      raise Failed, 'files_missing' if @missing.size * 10 > @listed

      tar.close
    end

    private

    def each_blob(&)
      last_id = ActiveStorage::Blob.maximum(:id).to_i
      blobs = ActiveStorage::Blob.where(id: ..last_id).order(:id).limit(BATCH)
      from = 0

      loop do
        batch = blobs.where('id > ?', from).select(:id, :key, :checksum, :byte_size, :service_name).to_a

        break if batch.empty?

        batch.each(&)
        from = batch.last.id
      end
    end

    def note(blob, result)
      @missing << blob if result == :missing
      @damaged << blob if result == :damaged
    end

    # A file can be deleted, or still be on its way to the disk, while the copy runs. So each
    # problem is looked at once more: a file whose row is gone doesn't count, and a file that
    # is whole now is added (when unpacked, a later entry replaces an earlier one).
    def look_again(tar)
      missing = @missing
      damaged = @damaged
      @missing = []
      @damaged = []

      missing.each { |blob| still_listed?(blob) ? note(blob, add(tar, blob)) : @listed -= 1 }
      damaged.each do |blob|
        next unless still_listed?(blob)

        whole?(blob) ? add(tar, blob, again: true) : @damaged << blob
      end
    end

    def still_listed?(blob)
      ActiveStorage::Blob.exists?(blob.id)
    end

    def add(tar, blob, again: false)
      service = ActiveStorage::Blob.services.fetch(blob.service_name)
      path = service.path_for(blob.key)

      File.open(path, 'rb') do |file|
        name = Pathname.new(path).relative_path_from(File.expand_path(service.root)).to_s
        size = file.size
        digest = nil

        tar.add_file_simple(name, 0o644, size) { |out| digest = copy(file, size, out) }

        unless again
          @copied += 1
          @bytes += size
        end

        matches?(blob, size, digest) ? :copied : :damaged
      end
    rescue Errno::ENOENT, ActiveStorage::InvalidKeyError
      :missing
    end

    # The tar has already promised this many bytes.
    def copy(file, size, out)
      digest = Digest::MD5.new
      buffer = String.new(encoding: Encoding::BINARY)

      while size.positive?
        chunk = file.read([CHUNK, size].min, buffer) || raise(Failed, 'files_failed')

        digest << chunk
        out.write(chunk)
        size -= chunk.bytesize
      end

      digest.base64digest
    end

    def whole?(blob)
      path = ActiveStorage::Blob.services.fetch(blob.service_name).path_for(blob.key)

      matches?(blob, File.size(path), Digest::MD5.file(path).base64digest)
    rescue Errno::ENOENT
      false
    end

    def matches?(blob, size, digest)
      size == blob.byte_size && (blob.checksum.blank? || digest == blob.checksum)
    end
  end
end
