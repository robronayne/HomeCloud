module Checks
  # The newest patching, step by step. The steps are named after the machines
  class Patching < Base
    MARKS = { "Succeeded" => "done", "Running" => "now", "Failed" => "FAILED", "Error" => "FAILED" }.freeze

    def initialize(label: "Latest patching workflow")
      @label = label
    end

    def look
      workflow = Actions::StartPatching.latest
      return info("No patch workflow was found in the last two weeks.") unless workflow

      status = workflow["status"] || {}
      steps = (status["nodes"] || {}).values.select { |node| node["type"] == "Pod" }.sort_by { |node| node["startedAt"].to_s }
      lines = steps.map { |node| "#{node['displayName']}: #{MARKS.fetch(node['phase'], 'waiting')}" }
      started = "Started #{ago(Time.zone.parse(workflow.dig('metadata', 'creationTimestamp')))}"
      case status["phase"]
      when "Succeeded" then ok("Argo reports that the latest patch workflow succeeded. #{started}.", lines:)
      when "Failed", "Error" then bad("#{started}, failed", lines:)
      else waiting("#{started}, #{status['progress']} steps done", lines:)
      end
    end
  end
end
