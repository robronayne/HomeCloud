module Checks
  # Pods that neither run nor are done
  class Pods < Base
    def initialize(label:, node: nil)
      @label = label
      @node = node
    end

    def look
      pods = ::Kubernetes.list(:pod)
      pods = pods.select { |pod| pod.dig("spec", "nodeName") == @node } if @node
      wrong = pods.reject do |pod|
        phase = pod.dig("status", "phase")
        phase == "Succeeded" || (phase == "Running" && ::Kubernetes.true?(pod, "Ready"))
      end
      return ok("No pods found#{@node ? " on #{@node}" : ''}.") if pods.empty?
      return ok("All #{pods.size} pods are Running with Ready=True or have phase Succeeded.") if wrong.empty?

      bad("#{wrong.size} not ready", lines: wrong.map { |pod| "#{pod['metadata'].values_at('namespace', 'name').join('/')}: #{reason(pod)}" })
    end

    private

    def reason(pod)
      waiting = Array(pod.dig("status", "containerStatuses")).filter_map { |container| container.dig("state", "waiting", "reason") }.first
      waiting || pod.dig("status", "reason") || pod.dig("status", "phase")
    end
  end
end
