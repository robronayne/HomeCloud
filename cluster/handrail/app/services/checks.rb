module Checks
  # loading  still asking
  # ok       green, and the step may be done
  # bad      something is wrong
  # waiting  not yet
  # unknown  what it asks does not answer
  # info     only something to read
  Result = Data.define(:state, :label, :text, :lines, :graph, :transcript) do
    def initialize(state:, label:, text: nil, lines: [], graph: nil, transcript: nil) = super
  end

  module_function

  # All at the same time, since each waits for something else
  def run(checks)
    checks.map { |check| Thread.new { Rails.application.executor.wrap { check.result } } }.map(&:value)
  end
end
