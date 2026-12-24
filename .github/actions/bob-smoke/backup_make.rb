# frozen_string_literal: true

# Smoke test, step 1 (run by smoke.sh with `rails runner` inside the image): invents some
# files, then makes a copy with the app's own code into the folder given as the argument.
# The folder writer below exists only here; the app can write to its bucket and nowhere else.
class FolderStore
  def initialize(folder)
    @folder = folder
  end

  def check_lock!; end

  def start(key)
    Upload.new(File.join(@folder, File.basename(key)))
  end

  class Upload
    def initialize(path)
      @path = path
      @file = File.open("#{path}.unfinished", 'wb')
    end

    delegate :write, to: :@file

    def complete
      @file.close
      File.rename("#{@path}.unfinished", @path)
    end

    def abort
      File.delete("#{@path}.unfinished")
    end
  end
end

def memory_kb(name)
  File.read('/proc/self/status')[/^#{name}:\s+(\d+)/, 1].to_i
end

BIG = 300 * 1024 * 1024
MEMORY_LIMIT_KB = 150 * 1024

folder = ARGV.fetch(0)
FileUtils.mkdir_p(folder)

Account.create!(name: 'Example', timezone: 'UTC', locale: 'en-US')

blobs = Array.new(30) do |i|
  ActiveStorage::Blob.create_and_upload!(io: StringIO.new(SecureRandom.bytes(1000 * (i + 1))), filename: "#{i}.pdf")
end

big = Tempfile.new
IO.copy_stream('/dev/urandom', big, BIG)
big.rewind
ActiveStorage::Blob.create_and_upload!(io: big, filename: 'big.pdf')

File.delete(blobs[0].service.path_for(blobs[0].key))
File.write(blobs[1].service.path_for(blobs[1].key), 'damaged')

# A fixed day, so the test doesn't depend on the date it runs.
run = BobBackupRun.claim(Time.utc(2027, 1, 15, 12)) || abort('No run could start')

GC.start
File.write('/proc/self/clear_refs', '5') # Starts the peak (VmHWM) again from here.
before = memory_kb('VmRSS')
BobBackup::Runner.new(run, settings: BobBackup::Settings.new, store: FolderStore.new(folder)).call
grown = memory_kb('VmHWM') - before

run.reload
abort("The run ended as #{run.state} (#{run.reason})") unless run.state == 'succeeded'
counts = [run.files_count, run.missing_count, run.damaged_count]
abort("Unexpected counts: #{counts}") unless counts == [30, 1, 1]
abort("Memory grew by #{grown} KB for a #{BIG / 1024} KB file") if grown > MEMORY_LIMIT_KB

puts "Copy made: #{run.bytes} bytes, memory grew by #{grown} KB"
