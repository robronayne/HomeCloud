module Responses
  class VpnLeak < Base
    title "VPN egress alert"
    alerts "VpnLeak", "VpnNotTested"
    about "Check the lockdown policy, test result, Cilium and Gluetun."

    # What this cluster cannot do without has no button to stop it
    def stoppable = (namespace if Settings[:stop].key?(namespace.to_s.to_sym))

    def independent_fixes
      return {} unless bad?(:vpn) && (bad?(:leak) || bad?(:locked))

      { vpn: :restart_service }
    end

    check(:leak) { Checks::Leak.new(namespace) }
    check(:locked) { Checks::Resource.new(:vpnegress, "vpn", namespace:, condition: "LockedDown", label: "VPN lockdown policy") }
    check(:vpn) { Checks::Rollout.new("vpn/gluetun", label: "Gluetun deployment") }
    check(:cilium) { Checks::Metric.new(%(kube_daemonset_status_number_ready{daemonset="cilium"} == bool kube_daemonset_status_desired_number_scheduled{daemonset="cilium"}), label: "Cilium DaemonSet", pass: "The number of Ready Cilium pods matches the desired count.", otherwise: "Not ready", wrong: :bad) }
    check(:others) { Checks::Every.new(:vpnegress, is: { result: "Safe" }, label: "Leak tests of the other namespaces passed", except: "#{namespace}/vpn") }
    check(:sent) { Checks::Graph.new(%(sum(rate(container_network_transmit_bytes_total{namespace="#{namespace}"}[5m])) / 1024), label: "Network traffic sent by pods in #{namespace}", unit: " KB/s", hours: 6, digits: 1) }
    check(:running) { stoppable ? Checks::Stoppable.new(namespace) : Checks::Reading.new(%(kube_deployment_status_replicas_available{namespace="#{namespace}"}), label: "Available pods per deployment in #{namespace}") }
    check(:stopped) { Checks::Stopped.new(namespace) if stoppable }
    check(:kubectl) { Checks::Kubectl.new(:vpn, label: "VPN egress policy in #{namespace}", namespace:) if valid_namespace? }

    cause(:stopped, try: %i[start_namespace]) { "The latest leak test passed and the lockdown policy is active. Handrail can restore the deployments it stopped." if ok?(:leak) && ok?(:locked) && state(:stopped) == :info }
    cause(:leak) { "The lockdown policy is active and the latest leak test passed." if ok?(:leak) && ok?(:locked) }
    cause(:leak, try: %i[test_lockdown]) { "The last test detected a VPN bypass. Eligible deployments are already scaled to zero. Check Cilium and repeat the test." if bad?(:leak) && stoppable && ok?(:running) }
    cause(:leak, try: %i[stop_namespace test_lockdown]) { "Test pods reached the internet through the home IP address. Stop affected deployments and check Cilium." if bad?(:leak) }
    cause(:locked) { "The lockdown policy is missing. Eligible deployments are already scaled to zero. Check the VPN egress resource." if bad?(:locked) && stoppable && ok?(:running) }
    cause(:locked, try: %i[stop_namespace restart_kubernetes]) { "The operator does not report an active lockdown policy. Check the VPN egress resource and Cilium." if bad?(:locked) }
    cause(:vpn, try: %i[restart_service test_lockdown]) { "The Gluetun deployment is unavailable. Restore the VPN and repeat the leak test." if bad?(:vpn) }
    cause(:leak, try: %i[test_lockdown]) { "No conclusive leak test result is available. Check the test status before retrying." }

    option(:stop_namespace, namespace: :namespace) { stoppable }
    option :test_lockdown, namespace: :namespace
    option :restart_service, service: "vpn/gluetun"
    option :restart_kubernetes
    option(:start_namespace, namespace: :namespace) { stoppable }
  end
end
