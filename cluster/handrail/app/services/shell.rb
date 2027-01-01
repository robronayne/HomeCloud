require "open3"

# Runs one program with its arguments. Never a shell, so nothing in an argument can become a command
module Shell
  # The rest of this app's environment holds passwords, which no command needs
  KEEP = %w[PATH HOME LANG KUBECONFIG KUBERNETES_SERVICE_HOST KUBERNETES_SERVICE_PORT].freeze

  class Failed < StandardError; end

  module_function

  # What the first prints goes to the second, without ever being in the memory of this app
  def pipe(from, to, timeout: 3600)
    errors = Tempfile.new
    answer, said = IO.pipe
    reader, writer = IO.pipe(binmode: true)
    options = { unsetenv_others: true, pgroup: true, err: [errors.path, "a"] }
    first = Process.spawn(ENV.slice(*KEEP), *from.map(&:to_s), **options, in: File::NULL, out: writer)
    second = Process.spawn(ENV.slice(*KEEP), *to.map(&:to_s), **options, in: reader, out: said)
    [reader, writer, said].each(&:close)
    deadline = Database.monotonic + timeout
    left = [first, second]
    failed = false
    until left.empty?
      left.reject! { |pid| (done = Process.wait2(pid, Process::WNOHANG)) && (failed ||= !done.last.success?; true) }
      if Database.monotonic > deadline
        left.each { |pid| Process.kill("KILL", -pid) && Process.wait(pid) }
        raise Failed, "It was not done within #{timeout} seconds"
      end
      Kernel.sleep(0.1)
    end
    raise Failed, File.read(errors.path).lines.last(3).join.strip.presence || "It did not work" if failed

    answer.read
  rescue Errno::ENOENT => error
    raise Failed, error.message
  ensure
    answer&.close
    errors&.close!
  end

  # Yields each line of output as it comes, and returns all of it
  def run(*argv, stdin: nil, timeout: 60)
    output = +""
    Open3.popen2e(ENV.slice(*KEEP), *argv.map(&:to_s), unsetenv_others: true, pgroup: true) do |input, out, process|
      input.write(stdin) if stdin
      input.close
      deadline = Database.monotonic + timeout
      buffer = +""
      loop do
        left = deadline - Database.monotonic
        if left <= 0 || !out.wait_readable(left)
          Process.kill("KILL", -process.pid)
          raise Failed, "It gave no answer within #{timeout} seconds"
        end
        buffer << out.readpartial(4096)
        while (line = buffer.slice!(/.*\n/))
          output << line.scrub
          yield line.scrub.chomp if block_given?
        end
      rescue EOFError
        output << buffer.scrub
        yield buffer.scrub if block_given? && buffer.present?
        break
      end
      raise Failed, output.lines.last(3).join.strip.presence || "It ended with #{process.value.exitstatus}" unless process.value.success?
    end
    output
  rescue Errno::EPIPE, Errno::ENOENT, Errno::ESRCH => error
    raise Failed, error.message
  end
end
