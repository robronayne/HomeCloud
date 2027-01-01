require_relative "../test_helper"

class CommandTest < ActiveSupport::TestCase
  # Two steps, and the second waits until the test lets it go on
  class Slow < Actions::Base
    group "Test"
    title "Slow"
    about "x"
    class << self
      attr_accessor :gate
    end
    step("One") { say "first line" }
    step("Two") { Slow.gate.pop }
  end

  setup { Slow.gate = Queue.new }
  teardown { 5.times { Slow.gate << true } }

  def eventually
    100.times { yield and return true or Kernel.sleep(0.02) }
    flunk "It did not happen"
  end

  test "it shows how far it is while it runs" do
    command = Commands.start(Slow, {})
    eventually { command.steps.map(&:state) == %w[done running] }
    assert command.running?
    assert_equal "first line", command.output
    assert_equal command, Commands.find(command.id)
    Slow.gate << true
    eventually { command.state == "done" }
    assert_equal %w[done done], command.steps.map(&:state)
  end

  test "pressing twice starts it once" do
    first = Commands.start(Slow, {})
    assert_same first, Commands.start(Slow, {})
    assert_not_same first, Commands.start(Slow, {}, dry: true)
  end

  test "colors and very long output are cut" do
    command = Command.new(action: Slow, params: {})
    command.add("\e[31mred\e[0m")
    assert_equal "red", command.output
    (Command::MAX_LINES + 5).times { |number| command.add(number) }
    assert_equal Command::MAX_LINES, command.output.lines.size
  end
end

class ShellTest < ActiveSupport::TestCase
  test "it passes on each line as it comes" do
    lines = []
    assert_equal "a\nb", Shell.run("printf", 'a\nb') { |line| lines << line }
    assert_equal %w[a b], lines
  end

  test "an argument is never a command" do
    assert_equal "$(id); `id`\n", Shell.run("echo", "$(id); `id`")
  end

  test "the passwords of this app stay here" do
    assert_not_includes Shell.run("env"), "PASSWORD"
  end

  test "it says why something failed" do
    assert_equal "ls: cannot", assert_raises(Shell::Failed) { Shell.run("ls", "/none") }.message.first(10)
    assert_raises(Shell::Failed) { Shell.run("not-a-program") }
  end

  test "it does not wait forever" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_match(/no answer within/, assert_raises(Shell::Failed) { Shell.run("sleep", "20", timeout: 0.3) }.message)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end
end
