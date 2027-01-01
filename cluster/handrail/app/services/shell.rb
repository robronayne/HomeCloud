require "open3"

# Runs one program with its arguments. Never a shell, so nothing in an argument can become a command
module Shell
  # The rest of this app's environment holds passwords, which no command needs
  KEEP = %w[PATH HOME LANG KUBECONFIG KUBERNETES_SERVICE_HOST KUBERNETES_SERVICE_PORT].freeze
  # What ssh itself ends with when it could not connect. Everything else comes from the other machine
  NO_CONNECTION = 255

  # "details" says where it failed, for the log
  class Failed < StandardError
    attr_reader :details

    def initialize(message = nil, **details)
      super(message)
      @details = details
    end
  end

  module_function

  # What the first prints goes to the second, without ever being in the memory of this app
  def pipe(from, to, timeout: 3600)
    started = Database.monotonic
    errors = [Tempfile.new, Tempfile.new]
    answer, said = IO.pipe
    reader, writer = IO.pipe(binmode: true)
    options = { unsetenv_others: true, pgroup: true }
    first = Process.spawn(ENV.slice(*KEEP), *from.map(&:to_s), **options, in: File::NULL, out: writer, err: errors.first.path)
    second = Process.spawn(ENV.slice(*KEEP), *to.map(&:to_s), **options, in: reader, out: said, err: errors.last.path)
    [reader, writer, said].each(&:close)
    deadline = started + timeout
    left = { first => from, second => to }
    failed = {}
    until left.empty?
      left.reject! { |pid, argv| (done = Process.wait2(pid, Process::WNOHANG)) && (failed[argv] = done.last unless done.last.success?; true) }
      if Database.monotonic > deadline
        left.each_key { |pid| Process.kill("KILL", -pid) && Process.wait(pid) }
        left.each_value { |argv| report_failure(argv, started, reason: "timeout", text: "It was not done within #{timeout} seconds") }
        raise Failed.new("It was not done within #{timeout} seconds", **describe(left.values.last), reason: "timeout")
      end
      Kernel.sleep(0.1)
    end
    # Both, since one that ends early makes the other fail too
    failures = [from, to].zip(errors).filter_map do |argv, file|
      report_failure(argv, started, status: failed[argv], output: File.read(file.path)) if failed[argv]
    end
    text = errors.map { |file| File.read(file.path) }.join
    raise Failed.new(text.lines.last(3).join.strip.presence || "It did not work", **failures.first) if failures.any?

    [from, to].each { |argv| report_success(argv, started) }
    answer.read
  rescue Errno::ENOENT => error
    raise Failed.new(error.message, failed_at: "handrail", reason: "not started")
  ensure
    answer&.close
    errors&.each(&:close!)
  end

  # Yields each line of output as it comes, and returns all of it
  def run(*argv, stdin: nil, timeout: 60)
    started = Database.monotonic
    output = +""
    Open3.popen2e(ENV.slice(*KEEP), *argv.map(&:to_s), unsetenv_others: true, pgroup: true) do |input, out, process|
      begin
        input.write(stdin) if stdin
        input.close
      rescue Errno::EPIPE
        nil # It ended already, and its output says why
      end
      deadline = started + timeout
      buffer = +""
      loop do
        left = deadline - Database.monotonic
        if left <= 0 || !out.wait_readable(left)
          Process.kill("KILL", -process.pid)
          text = "It gave no answer within #{timeout} seconds"
          raise Failed.new(text, **report_failure(argv, started, reason: "timeout", output: output + buffer, text:))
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
      unless process.value.success?
        details = report_failure(argv, started, status: process.value, output:)
        raise Failed.new(output.lines.last(3).join.strip.presence || "It ended with #{process.value.exitstatus}", **details)
      end
    end
    report_success(argv, started, output:)
    output
  rescue Errno::EPIPE, Errno::ENOENT, Errno::ESRCH => error
    raise Failed.new(error.message, **report_failure(argv, started, reason: error.is_a?(Errno::ENOENT) ? "not started" : "ended early", text: error.message))
  end

  # What ran, and on which machine
  def describe(argv)
    argv = argv.map(&:to_s)
    return { program: argv.first, ran: argv.join(" ").truncate(500) } unless argv.first == "ssh"

    address = argv[-2].split("@").last
    machine = address == Settings[:vm][:address] ? "vm" : Settings.machines.find { |_, item| item[:address] == address }&.first
    { program: "ssh", ran: argv.last, machine: machine || address }
  end

  def report_success(argv, started, output: nil)
    what = describe(argv)
    level = Events.context[:command] && !Events.context[:expected] ? :info : :debug
    Events.write(level, "program.done", "Ran #{what[:ran]}#{" on #{what[:machine]}" if what[:machine]}", **what,
                 seconds: seconds_since(started), output: (Events.tail(output) unless Events.context[:quiet]))
  end

  # Writes it down, and returns where it failed
  def report_failure(argv, started, status: nil, reason: nil, output: nil, text: nil)
    what = describe(argv)
    exit = status&.exitstatus
    reason ||= exit ? "exit #{exit}" : "signal #{status.termsig}"
    last = text || output.to_s.delete("\x1e").lines.map(&:strip).reject(&:empty?).last
    place, sentence =
      if reason == "not started" then ["handrail", "Handrail could not start #{what[:program]}"]
      elsif what[:machine] && exit == NO_CONNECTION then ["connection", "No SSH connection to #{what[:machine]}"]
      elsif what[:machine] then ["remote host", "#{what[:ran]} failed on #{what[:machine]} (#{reason})"]
      elsif what[:program] == "kubectl" then ["kubernetes", "kubectl failed (#{reason})"]
      else ["handrail", "#{what[:program]} failed (#{reason})"]
      end
    details = { failed_at: place, reason:, machine: what[:machine] }.compact
    Events.failure("program.failed", [sentence, last].compact.join(": "), **what, **details, exit:, seconds: seconds_since(started), output: Events.tail(output))
    details
  end

  def seconds_since(started) = (Database.monotonic - started).round(1)
end
