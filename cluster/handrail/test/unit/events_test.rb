require_relative "../test_helper"
require_relative "../../lib/json_lines"

# What the log says when something fails, since that is all there is to find out why
class EventsTest < ActiveSupport::TestCase
  class Remote < Actions::Base
    group "Test"
    title "Remote"
    about "x"
    param :key, "Key", /\A\w+\z/, secret: true
    step("Ask the Pi") { on_machine "worker1", "restart-kubernetes" }
  end

  class Waits < Actions::Base
    group "Test"
    title "Waits"
    about "x"
    step("Wait for it") { wait_until("it did not come back", timeout: 30) { raise Unavailable.new("Kubernetes does not answer", failed_at: "kubernetes") } }
  end

  class Broken < Actions::Base
    group "Test"
    title "Broken"
    about "x"
    step("Divide") { 1 / 0 }
  end

  setup do
    @log = StringIO.new
    logger = ActiveSupport::Logger.new(@log, level: :info)
    logger.formatter = JsonLines.new
    replace(Rails, :logger) { logger }
  end

  def events(name = nil) = @log.string.lines.map { |line| JSON.parse(line) }.select { |event| name.nil? || event["event"] == name }

  # A program with the name ssh, which ends like the real one
  def ssh_ends_with(code, text)
    Dir.mktmpdir do |folder|
      File.write("#{folder}/ssh", "#!/bin/sh\necho '#{text}'\nexit #{code}\n")
      File.chmod(0o755, "#{folder}/ssh")
      path = ENV["PATH"]
      ENV["PATH"] = "#{folder}:#{path}"
      yield
    ensure
      ENV["PATH"] = path
    end
  end

  test "a command that failed on a Pi says which Pi, what ran there, and why" do
    ssh_ends_with(1, "ERROR This Pi runs no Kubernetes") { perform(Remote, { key: "abc" }) }

    failure = events("program.failed").sole
    assert_equal ["error", "remote host", "worker1", "restart-kubernetes", 1], failure.values_at("level", "failed_at", "machine", "ran", "exit")
    assert_match(/failed on worker1 \(exit 1\): ERROR This Pi runs no Kubernetes/, failure["message"])
    ending = events("command.failed").sole
    assert_equal ["error", "remote host", "worker1", "Ask the Pi"], ending.values_at("level", "failed_at", "machine", "step")
    assert_equal ending["command"], failure["command"]
  end

  test "a Pi that was not reached is something else" do
    ssh_ends_with(255, "ssh: connect to host 10.77.0.11 port 22: No route to host") { perform(Remote, { key: "abc" }) }
    assert_equal "connection", events("program.failed").sole["failed_at"]
    assert_equal "connection", events("command.failed").sole["failed_at"]
  end

  test "a failure in a check is a warning, with its alert and what it asked" do
    check = Checks::Machine.new("worker2", "health", label: "Health")
    ssh_ends_with(1, "no") { Events.with(alert: "PiDown", check: "health") { check.result } }
    assert_equal %w[warn PiDown health worker2], events("program.failed").sole.values_at("level", "alert", "check", "machine")
  end

  test "a secret is never in it, also when a program repeats it" do
    ssh_ends_with(1, "I do not like verysecretkey") { perform(Remote, { key: "verysecretkey" }) }
    assert_not_includes @log.string, "verysecretkey"
    assert_includes @log.string, "(hidden)"
    Events.info("x", "the password is #{ENV['HANDRAIL_PASSWORD']}")
    assert_not_includes @log.string, ENV["HANDRAIL_PASSWORD"]
  end

  test "waiting writes the same problem once, and the end says what it was" do
    perform(Waits)
    assert_equal 1, events("step.waiting").size
    assert_equal ["kubernetes", "Kubernetes does not answer", "timeout while waiting"], events("command.failed").sole.values_at("failed_at", "last_problem", "reason")
  end

  test "an error in the code says where" do
    perform(Broken)
    crash = events("command.crashed").sole
    assert_equal ["handrail", "ZeroDivisionError"], crash.values_at("failed_at", "error")
    assert_includes crash["trace"], "events_test.rb"
  end

  test "a service that does not answer is there with its query and its answer" do
    stub_request(:get, %r{/api/v1/query}).to_return(status: 400, body: "parse error")
    assert_raises(Unavailable) { Prometheus.query("up{") }
    assert_equal ["prometheus", 400, "up{", "parse error"], events("http.failed").sole.values_at("failed_at", "status", "query", "output")
  end

  test "each line is one line of JSON, whatever is in it" do
    Rails.logger.error("two\nlines \xFF")
    Rails.logger.info("")
    assert_equal [{ "level" => "error", "message" => "two\nlines �" }], events
  end

  test "a request is one line, and what the page asks for every second is none" do
    RequestLog.on = true
    get = Rack::MockRequest.env_for("/login")
    Rails.application.call(get)
    Rails.application.call(Rack::MockRequest.env_for("/up"))
    assert_equal ["GET /login 200"], events("request").map { |event| event["message"] }
  ensure
    RequestLog.on = false
  end
end
