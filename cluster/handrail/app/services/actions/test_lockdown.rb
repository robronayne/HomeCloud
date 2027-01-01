module Actions
  class TestLockdown < Base
    group "Keys and VPN"
    title "Run a VPN leak test"
    button "Run a VPN leak test in %{namespace}"
    about "Six pods try to reach the internet without the VPN."
    settles_at_once
    param :namespace, "Namespace", -> { Kubernetes.list(:vpnegress).map { |egress| egress.dig("metadata", "namespace") }.sort }

    evidence { |values| [Checks::Leak.new(values[:namespace])] }

    step "Request a test" do
      @before = egress.dig("status", "testedAt") unless dry
      kubectl "patch", "vpnegress", "vpn", "-n", params[:namespace], "--subresource=status", "--type=merge",
              "-p", '{"status":{"testedAt":null}}'
    end

    step "Wait for the result" do
      note("It starts within 5 minutes")
      result = wait_until("there was no answer from the test", timeout: 900, every: 5) do
        status = egress["status"]
        status["result"] if status["testedAt"].present? && status["testedAt"] != @before
      end
      stop!("Pods got around the VPN: #{egress.dig('status', 'leaks')}") if result == "Leak"
      stop!("The test was inconclusive. Check internet and VPN connectivity.") if result == "Inconclusive"
      conclude "No test pod bypassed the VPN.", (fix(:start_namespace, namespace: params[:namespace]) if Settings[:stop].key?(params[:namespace].to_sym))
    end

    def egress = Kubernetes.get(:vpnegress, "vpn", namespace: params[:namespace])
  end
end
