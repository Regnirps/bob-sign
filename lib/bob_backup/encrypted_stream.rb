# frozen_string_literal: true

module BobBackup
  # What a program or a block writes, encrypted by age, read back in parts. Nothing is
  # kept: the bytes go through pipes. The output of a program that failed looks like any
  # other output, so the reader must call finish! before it treats the stream as whole.
  class EncryptedStream
    QUIET_LIMIT = 15.minutes.to_i
    EXIT_LIMIT = 60
    CHUNK = 64 * 1024

    def initialize(recipient)
      @children = {}
      @part = String.new(encoding: Encoding::BINARY)
      @chunk = String.new(encoding: Encoding::BINARY)
      age_input, @input = IO.pipe(binmode: true)
      @output, age_output = IO.pipe(binmode: true)

      start('encrypt_failed', {}, ['age', '--encrypt', '--recipient', recipient], in: age_input, out: age_output)
    rescue Failed
      close
      raise
    ensure
      age_input&.close
      age_output&.close
    end

    def from_program(reason, env, command)
      start(reason, env, command, in: File::NULL, out: @input)
    ensure
      @input.close
    end

    def from_block(reason)
      @writer_reason = reason
      @writer = Thread.new do
        Thread.current.report_on_exception = false

        yield @input
      ensure
        @input.close
      end
    end

    # The next part, or nil at the end. Yields the size of each piece as it arrives. Every
    # part is the same string, filled again, so a part must be used before the next is read.
    def read_part(size)
      @part.clear

      while @part.bytesize < size
        raise Failed, 'no_output' unless @output.wait_readable(QUIET_LIMIT)

        chunk = @output.read_nonblock([CHUNK, size - @part.bytesize].min, @chunk, exception: false)

        break if chunk.nil?
        next if chunk == :wait_readable

        @part << chunk
        yield chunk.bytesize if block_given?
      end

      @part unless @part.empty?
    end

    # Raises unless every program ended well and the block wrote all it had. age is asked
    # first: when it dies, whatever writes to it fails too.
    def finish!
      @children.each { |reason, child| raise Failed, reason unless child.join(EXIT_LIMIT)&.value&.success? }

      raise Failed, @writer_reason if @writer && !@writer.join(EXIT_LIMIT)
    rescue Failed
      raise
    rescue StandardError => e # The block's own error, which join raises again.
      BobBackup.log_error('stream failed', e)

      raise Failed, @writer_reason
    end

    def stop_programs
      @children.each_value do |child|
        Process.kill(:KILL, child.pid) if child.alive?
      rescue Errno::ESRCH
        nil
      end
    end

    def close
      stop_programs
      @writer&.kill
      [@input, @output].compact.each { |io| io.close unless io.closed? }
    end

    private

    # The program sees only the environment given here, plus PATH. What it says on stderr is
    # dropped, because it can name the database host and user.
    def start(reason, env, command, **)
      pid = Process.spawn({ 'PATH' => ENV.fetch('PATH', nil), **env }, *command, unsetenv_others: true,
                                                                                 err: File::NULL, **)

      @children[reason] = Process.detach(pid)
    rescue SystemCallError
      raise Failed, reason
    end
  end
end
