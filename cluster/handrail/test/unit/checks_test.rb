require_relative "../test_helper"

class ChecksTest < ActiveSupport::TestCase
  def state(check) = check.result.state

  test "metric is green when every answer is not 0" do
    check = Checks::Metric.new("up", label: "It answers", otherwise: "Not yet")
    prometheus_says([{ node: "master" }, 1])
    assert_equal :ok, state(check)
    prometheus_says([{ node: "master" }, 1], [{ node: "worker2" }, 0])
    assert_equal [:waiting, "Not yet · worker2"], [check.result.state, check.result.text]
    prometheus_says
    assert_equal :waiting, state(check)
  end

  test "what does not answer is unknown, and never green" do
    stub_request(:get, /prometheus|9090/).to_timeout
    stub_request(:get, /8001/).to_return(status: 403)
    assert_equal :unknown, state(Checks::Metric.new("up", label: "x"))
    result = Checks::Pods.new(label: "x").result
    assert_equal [:unknown, "Kubernetes answered 403"], [result.state, result.text]
  end

  test "a mistake in a check does not break the page" do
    assert_equal :unknown, state(Checks::Resource.new(:nonsense, "x", label: "x"))
  end

  test "resource compares what the object says" do
    kubernetes_has("/apis/homecloud.internal/v1alpha1/namespaces/vpn/vpnegresses/vpn", object("vpn", status: { result: "Leak" }))
    result = Checks::Resource.new(:vpnegress, "vpn", namespace: "vpn", is: { result: "Safe" }, label: "Safe").result
    assert_equal [:bad, "Leak"], [result.state, result.text]
    assert_equal :bad, state(Checks::Resource.new(:vpnegress, "vpn", namespace: "vpn", condition: "LockedDown", label: "Locked"))
  end

  test "resource wants a time from after the run began" do
    path = "/apis/homecloud.internal/v1alpha1/namespaces/vpn/expiringcredentials/protonvpn"
    check = Checks::Resource.new(:expiringcredential, "protonvpn", namespace: "vpn", today: :changedAt, label: "New key")
    kubernetes_has(path, object("protonvpn", status: { changedAt: 40.days.ago.iso8601 }))
    assert_equal :waiting, state(check)
    kubernetes_has(path, object("protonvpn", status: { changedAt: 26.hours.ago.iso8601 }))
    check.started_at = 27.hours.ago # Began yesterday, and finished today
    assert_equal :ok, state(check)
  end

  test "every names the ones that are not ready" do
    kubernetes_has("/api/v1/nodes", { items: [object("master", ready: true), object("worker1", ready: false)] })
    result = Checks::Every.new(:node, label: "Pis").result
    assert_equal [:bad, "1 of 2 not Ready", ["worker1"]], [result.state, result.text, result.lines]
  end

  test "rollout tells stopped, starting and running apart" do
    path = "/apis/apps/v1/namespaces/vpn/deployments/gluetun"
    check = Checks::Rollout.new("vpn/gluetun", label: "VPN")
    status = { observedGeneration: 2, updatedReplicas: 1, availableReplicas: 1 }
    kubernetes_has(path, object("gluetun", spec: { replicas: 0 }), object("gluetun", spec: { replicas: 1 }, generation: 3, status:),
                   object("gluetun", spec: { replicas: 1 }, generation: 2, status:))
    assert_equal %i[bad waiting ok], Array.new(3) { state(check) }
  end

  test "a rollout that takes too long is a failure and not a start" do
    away = ->(since) { { conditions: [{ type: "Available", status: "False", lastTransitionTime: since.utc.iso8601 }] } }
    kubernetes_has("/apis/apps/v1/namespaces/vpn/deployments/gluetun", object("gluetun", spec: { replicas: 1 }, status: away.call(1.minute.ago)),
                   object("gluetun", spec: { replicas: 1 }, status: away.call(20.minutes.ago)))
    check = Checks::Rollout.new("vpn/gluetun", label: "VPN")
    assert_equal :waiting, check.result.state
    assert_equal [:bad, "The deployment became unavailable 20 minutes ago."], check.result.then { |result| [result.state, result.text] }
  end

  test "pods that are done are fine" do
    kubernetes_has("/api/v1/pods", { items: [
      object("job", namespace: "a", status: { phase: "Succeeded" }), object("good", namespace: "a", status: { phase: "Running" }, ready: true),
      object("bad", namespace: "a", status: { phase: "Pending", containerStatuses: [{ state: { waiting: { reason: "ImagePullBackOff" } } }] }, ready: false)
    ] })
    assert_equal ["a/bad: ImagePullBackOff"], Checks::Pods.new(label: "x").result.lines
  end

  test "device knows the networks of the house" do
    assert_equal :info, state(Checks::Device.new("10.78.0.3"))
    assert_equal :unknown, state(Checks::Device.new("not an address"))
    prometheus_says([{ device: "phone", os: "iOS" }, 1])
    assert_equal "phone", Checks::Device.new("100.70.1.1").result.label
    prometheus_says
    assert_equal :bad, state(Checks::Device.new("100.70.1.1"))
    assert_equal :unknown, state(Checks::Device.new("203.0.113.9"))
  end

  test "space needs both numbers" do
    check = Checks::Space.new("vm", "/mnt/media")
    prometheus_answers(/avail/ => 220.megabytes, /size/ => 2.gigabytes)
    assert_equal [:bad, "89% used, 220 MB free"], check.result.then { |result| [result.state, result.text] }
    prometheus_answers(/avail/ => 1.gigabyte, /size/ => 2.gigabytes)
    assert_equal :ok, state(check)
    [{ /avail/ => 1 }, { /size/ => 1 }, {}].each { |answers| prometheus_answers(answers); assert_equal :unknown, state(check) }
  end

  test "the table of nodes is what kubectl prints" do
    ran = shell_answers { "NAME      STATUS   ROLES\nworker1   Ready    <none>\n" }
    result = Checks::Nodes.new.result
    assert_equal [:info, ["NAME      STATUS   ROLES", "worker1   Ready    <none>"]], [result.state, result.lines]
    assert_equal %w[kubectl get nodes -o wide], ran.first.first # A flag such as --request-timeout keeps it from using the account of the pod
    replace(Shell, :run) { |*| raise Shell::Failed, "The connection to the server was refused" }
    assert_equal :unknown, Checks::Nodes.new.result.state
  end

  test "schedulable asks Kubernetes" do
    kubernetes_has("/api/v1/nodes/worker1", object("worker1", spec: { unschedulable: true }), object("worker1"))
    assert_equal %i[waiting ok], Array.new(2) { state(Checks::Schedulable.new("worker1")) }
  end

  test "stoppable says what stays" do
    kubernetes_has("/apis/apps/v1/namespaces/monitoring/deployments", { items: [object("loki", spec: { replicas: 1 }), object("grafana", spec: { replicas: 1 }), object("glance", spec: { replicas: 0 })] })
    kubernetes_has("/apis/apps/v1/namespaces/monitoring/statefulsets", { items: [] })
    kubernetes_has("/apis/apps/v1/namespaces/monitoring/daemonsets", { items: [object("fluent-bit")] })
    result = Checks::Stoppable.new("monitoring").result
    assert_equal [:info, "Deployments to scale down (1) · grafana"], [result.state, result.text]
    assert_equal ["grafana: Eligible, desired replicas = 1", "glance: Scaled to zero", "loki: Excluded by policy", "fluent-bit: Excluded (daemonset)"], result.lines
  end

  test "the other namespaces are not this one" do
    kubernetes_has("/apis/homecloud.internal/v1alpha1/vpnegresses", { items: [object("vpn", namespace: "apps", status: { result: "Leak" }), object("vpn", namespace: "argo", status: { result: "Safe" })] })
    assert_equal :ok, state(Checks::Every.new(:vpnegress, is: { result: "Safe" }, label: "Others", except: "apps/vpn"))
  end

  test "got_in only counts a login after the last wrong password" do
    request = ->(status) { %({"DownstreamStatus":#{status},"RequestMethod":"POST"}) }
    check = Checks::GotIn.new("100.1.1.1", "grafana")
    loki_says([5.minutes.ago, request.(401)], [9.minutes.ago, request.(200)])
    assert_equal :ok, state(check)
    loki_says([5.minutes.ago, request.(401)], [2.minutes.ago, request.(200)])
    assert_equal :bad, state(check)
    loki_says
    assert_equal :unknown, state(check)
  end

  test "log is judged by what is expected" do
    loki_says([1.minute.ago, "I/O error"])
    assert_equal %i[bad ok info], [:none, :some, nil].map { |expect| state(Checks::Log.new("{}", label: "x", expect:)) }
    loki_says
    assert_equal %i[ok waiting info], [:none, :some, nil].map { |expect| state(Checks::Log.new("{}", label: "x", expect:)) }
  end

  test "SSH prompts do not trigger errors or consume the output limit" do
    shell_answers { "\x1ejournalctl -k | grep 'I/O error'\nolder\n  first\n\x1euptime \nsecond\n" }
    result = Checks::Machine.new("master", "disk-log", label: "Disk log", bad: /I\/O error/, limit: 1).result
    assert_equal :ok, result.state
    assert_equal ["  first", "second"], result.lines
    assert_equal "$ journalctl -k | grep 'I/O error'\n  first\n\n$ uptime\nsecond", result.transcript
    assert result.text.present?
  end

  test "older SSH scripts and a single line of output still get a prompt" do
    shell_answers { "unmounted\n" }
    result = Checks::Machine.new("master", "ssd-state", label: "SSD").result
    assert_equal "$ ssh master ssd-state\nunmounted", result.transcript
    assert_equal ["unmounted"], result.lines
  end

  test "Kubernetes tables use fixed read-only arguments" do
    ran = shell_answers { "NAME   READY\napp    1/1\n" }
    result = Responses.for(alert("PiOutOfService", node: "worker1")).checks[:kubectl].result
    assert_equal %w[kubectl get pods -A --field-selector spec.nodeName=worker1 -o wide], ran.first.first
    assert_equal "$ #{ran.first.first.join(' ')}\nNAME   READY\napp    1/1", result.transcript
    assert_raises(KeyError) { Checks::Kubectl.new(:secrets, label: "Invalid") }
    assert_raises(ArgumentError) { Checks::Kubectl.new(:pods, node: "--help", label: "Invalid") }
    assert_raises(ArgumentError) { Checks::Kubectl.new(:vpn, namespace: "--help", label: "Invalid") }
    assert_equal 1, ran.size
  end

  test "the VPN test separates Kubernetes status and Loki entries" do
    kubernetes_has("/apis/homecloud.internal/v1alpha1/namespaces/apps/vpnegresses/vpn",
                   object("vpn", status: { result: "Safe", conditions: [{ type: "LockedDown", message: "Applied" }] }))
    loki_says([1.minute.ago, "Test completed"])
    result = Checks::Leak.new("apps").result
    assert_equal :ok, result.state
    assert_match(/reported Safe/, result.text)
    assert_includes result.transcript, "LockedDown: Applied\n\nLogQL> "
    assert_includes result.transcript, "Test completed"
  end

  test "passing incident metrics name the criterion" do
    prometheus_says(1)
    Responses.all.each do |response|
      response.alerts.each do |name|
        item = alert(name, node: "master", namespace: "apps", name: "example", claim: "example", ip: "100.70.0.2")
        Responses.for(item).checks.each_value do |check|
          next unless check.is_a?(Checks::Metric)

          result = check.result
          assert_equal :ok, result.state, name
          assert_match(/\A[A-Z]/, result.label)
          assert_match(/\A[A-Z]/, result.text)
          assert_no_match(/nonzero value for/, result.text)
        end
      end
    end
  end
end
