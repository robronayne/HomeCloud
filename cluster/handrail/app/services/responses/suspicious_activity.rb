module Responses
  class SuspiciousActivity < Base
    title "Falco rule triggered"
    alerts "SuspiciousActivity"
    about "Correlate the event with recent deployments and SSH sessions."

    def rule = label(:rule_name)

    check(:events) { Checks::Log.new(%({service="falco"} |= "#{rule}"), label: "Falco events for this rule, last 24 h", hours: 24, limit: 10) }
    check(:often) { Checks::Graph.new(%(sum(increase(falcosecurity_falco_rules_matches_total{rule_name="#{rule}"}[10m]))), label: "Rule matches per 10 minutes", hours: 24) }
    check(:deployed) { Checks::Reading.new(%(count(kube_pod_info unless kube_pod_info offset 1h) or vector(0)), label: "Pods created in the last hour") }
    check(:logins) { Checks::Log.new(%({service="ssh"} |= "Accepted"), label: "Accepted SSH logins on all machines, last 6 h", hours: 6, limit: 8) }

    cause(:events, try: %i[stop_namespace]) { "Verify the process, container and rule in the Falco event. Check recent deployments and SSH sessions before isolating affected workloads." }

    option(:stop_namespace, namespace: :namespace) { namespace && Settings[:stop].key?(namespace.to_sym) }
    option :restart_pi, machine: :node
    option :sync_secrets
  end
end
