module Responses
  class PiPaused < Base
    title "Kubernetes node cordoned"
    alerts "PiOutOfService"
    about "The scheduler skips cordoned nodes when placing new pods. Existing pods keep running."

    check(:paused) { Checks::Graph.new(%(kube_node_spec_unschedulable{node="#{node}"}), label: "Scheduling status · 1 = cordoned", hours: 3) }
    check(:scheduled) { Checks::Graph.new(%(count(kube_pod_info{node="#{node}"})), label: "Pods on #{node}", hours: 3) }
    check(:ready) { Checks::Resource.new(:node, node, condition: "Ready", label: "Kubernetes readiness on #{node}") }
    check(:open) { Checks::Schedulable.new(node) }
    check(:nodes) { Checks::Nodes.new }
    check(:patching) { Checks::Patching.new }
    check(:pods) { Checks::Pods.new(label: "Pod readiness on #{node}", node:) }
    check(:health) { health }
    check(:kubectl) { Checks::Kubectl.new(:pods, label: "Pods assigned to #{node}", node:) if kubernetes_node }

    cause(:open) { "Kubernetes reports that #{node} is schedulable again." if ok?(:open) }
    cause(:open) { "Kubernetes scheduling status is unavailable for #{node}." if unknown?(:open) }
    cause(:patching) { "The patch workflow is running. It uncordons #{node} when patching finishes." if state(:patching) == :waiting || says?(:patching, /: now$/) }
    cause(:ready, try: %i[restart_kubernetes]) { "Kubernetes does not report #{node} as Ready. Check the k3s service before uncordoning the node." if bad?(:ready) }
    cause(:open, try: %i[uncordon start_patching]) { "The patch workflow failed. Node #{node} is Ready but still cordoned. Check the failed step before resuming scheduling." if bad?(:patching) && ok?(:ready) && state(:open) == :waiting }
    cause(:open, try: %i[uncordon]) { "Node #{node} is Ready but cordoned. Existing pods keep running. Uncordon the node when maintenance is complete." if ok?(:ready) && state(:open) == :waiting && !unknown?(:patching) }

    option :uncordon, node: :node
    option :start_patching
    option :restart_kubernetes, node: :node
    option :restart_pi, machine: :node
  end
end
