require_relative "../test_helper"

class ActionsTest < ActiveSupport::TestCase
  test "every button says what it is and does something" do
    Actions.all.each do |action|
      assert action.title.present? && action.about.present? && action.group.present?, action.name
      assert action.steps.any?, action.name
    end
    assert_equal Actions.all.size, Actions.all.map(&:key).uniq.size
  end

  test "a button names its target in plain words" do
    { Actions::Uncordon => [{ node: "worker1" }, "Uncordon worker1"], Actions::RestartExporter => [{ machine: "postgres" }, "Restart node_exporter on postgres"],
      Actions::CheckDisk => [{ machine: "postgres", kind: "write" }, "Run write test on postgres"], Actions::DeployNow => [{}, "Sync Flux now"] }.each do |action, (values, title)|
      assert_equal title, action.title_for(values)
    end
    # Without its target, which is then chosen on the page
    assert_equal "Uncordon a node", Actions::Uncordon.title_for({})
    Actions.all.each do |action|
      names = action.params.reject(&:secret).map(&:name)
      title = action.title_for(names.index_with("x"))
      assert_no_match(/%\{|: x/, title) if action.instance_variable_get(:@button)
    end
  end

  test "only values from the list are accepted" do
    [{}, { node: "" }, { node: "nas" }, { node: "worker1; reboot" }, { node: "--all" }, { node: "worker1\nworker2" }].each do |values|
      assert_raises(Actions::Base::Invalid) { Actions::Uncordon.check(values) }
    end
    assert_equal({ node: "worker1" }, Actions::Uncordon.check(node: "worker1", other: "ignored"))
    assert_raises(Actions::Base::Invalid) { Actions.find!("system") }
  end

  test "a drill runs nothing" do
    prometheus_says
    kubernetes_has("/apis/external-secrets.io/v1/externalsecrets", { items: [object("a", namespace: "b")] })
    kubernetes_has("/apis/homecloud.internal/v1alpha1/vpnegresses", { items: [object("vpn", namespace: "apps")] })
    kubernetes_has("/apis/apps/v1/namespaces/apps/deployments", { items: [object("filebrowser", spec: { replicas: 1 })] })
    kubernetes_has("/apis/homecloud.internal/v1alpha1/namespaces/apps/volumebudgets", { items: [] })
    replace(Tailscale, :users) { [{ "status" => "suspended", "id" => "test", "loginName" => "sample" }] }
    typed = { key: "a" * 43 + "=", id: "AKIA" + "A" * 16, secret: "a" * 40, address: "100.76.1.2", fingerprint: "abc" }
    ran = shell_answers
    Actions.all.each do |action|
      values = action.params.to_h { |param| [param.name, param.typed? ? typed.fetch(param.name) : Array(param.options.call.first).last] }
      command = perform(action, values, dry: true)
      assert_equal "done", command.state, "#{action.key}: #{command.error}"
    end
    assert_empty ran
    assert_not_requested :post, /.*/
  end

  test "restart_service restarts and waits" do
    ran = shell_answers { |command| command.include?("status") ? "successfully rolled out\n" : "" }
    command = perform(Actions::RestartService, { service: "vpn/gluetun" })
    assert_equal [%w[kubectl rollout restart deployment/gluetun -n vpn], %w[kubectl rollout status deployment/gluetun -n vpn --timeout=5m]], ran.map(&:first)
    assert_equal %w[done done], command.steps.map(&:state)
    assert_includes command.output, "$ kubectl rollout restart deployment/gluetun -n vpn\n"
    assert_includes command.output, "successfully rolled out"
  end

  test "restart_service does not call a restart of nothing a success" do
    ran = shell_answers
    kubernetes_has("/apis/apps/v1/namespaces/vpn/deployments/gluetun", object("gluetun", spec: { replicas: 0 }))
    command = perform(Actions::RestartService, { service: "vpn/gluetun" })
    assert_equal "failed", command.state
    assert_match(/scaled to zero/, command.error)
    assert_empty ran
  end

  test "a step that fails stops the rest" do
    replace(Shell, :run) { |*| raise Shell::Failed, "forbidden" }
    command = perform(Actions::RestartService, { service: "vpn/gluetun" })
    assert_equal ["failed", "forbidden", %w[failed skipped]], [command.state, command.error, command.steps.map(&:state)]
  end

  test "sync_secret waits for a new value and not for the old one" do
    kubernetes_has("/apis/external-secrets.io/v1/externalsecrets", { items: [object("protonvpn", namespace: "vpn")] })
    kubernetes_has("/apis/external-secrets.io/v1/namespaces/vpn/externalsecrets/protonvpn",
                   *["old", "old", "new"].map { |time| object("protonvpn", ready: true, status: { refreshTime: time }) })
    shell_answers
    assert_equal "done", perform(Actions::SyncSecret, { secret: "vpn/protonvpn" }).state
    assert_requested :get, /externalsecrets\/protonvpn/, times: 3
  end

  test "it gives up after a while" do
    kubernetes_has("/apis/external-secrets.io/v1/externalsecrets", { items: [object("protonvpn", namespace: "vpn")] })
    kubernetes_has("/apis/external-secrets.io/v1/namespaces/vpn/externalsecrets/protonvpn", object("protonvpn", ready: false, status: { refreshTime: "old" }))
    shell_answers
    assert_equal "Timed out after 2 minutes. The ExternalSecret did not refresh", perform(Actions::SyncSecret, { secret: "vpn/protonvpn" }).error
  end

  test "a leak is never called safe" do
    path = "/apis/homecloud.internal/v1alpha1/namespaces/apps/vpnegresses/vpn"
    kubernetes_has("/apis/homecloud.internal/v1alpha1/vpnegresses", { items: [object("vpn", namespace: "apps")] })
    shell_answers
    { "Safe" => "done", "Leak" => "failed", "Inconclusive" => "failed" }.each do |result, state|
      kubernetes_has(path, object("vpn", status: { testedAt: "before", result: "Safe" }), object("vpn", status: { result: "Safe" }),
                     object("vpn", status: { testedAt: "after", result:, leaks: "3/6" }))
      assert_equal state, perform(Actions::TestLockdown, { namespace: "apps" }).state, result
    end
  end

  test "restart_pi refuses when its disk is failing, but not when a drive is only missing" do
    failing = ->(*alerts) { Actions::RestartPi.failing_disk(alerts)&.name }
    assert_equal "DiskReadOnly", failing.(alert("DiskReadOnly", node: "master", mountpoint: "/"))
    missing = alert("DiskMissing", node: "master", mount: "/mnt/ssd")
    assert_nil failing.(missing, alert("DiskErrorLogged", node: "master"), alert("DiskTestFailed", node: "master", mount: "/mnt/ssd"))
    assert_equal "DiskReadOnly", failing.(missing, alert("DiskReadOnly", node: "master", mountpoint: "/"))

    alerts_are([raw_alert("DiskTestFailed", { node: "worker1", mount: "/" }, title: "/ on worker1 is failing")])
    ran = shell_answers
    command = perform(Actions::RestartPi, { machine: "worker1" })
    assert_equal "failed", command.state
    assert_includes command.error, "Disk write test failed on worker1"
    assert_empty ran
  end

  test "restart_pi is done once the Pi started again" do
    boots = %w[one one] + [nil] + %w[two]
    ran = shell_answers { |command| command.end_with?("boot-id") ? (boots.shift || raise(Shell::Failed, "no route")) : "" }
    kubernetes_has("/api/v1/nodes/worker1", object("worker1", ready: false), object("worker1", ready: true))
    command = perform(Actions::RestartPi, { machine: "worker1" })
    assert_equal ["done", nil], [command.state, command.error]
    window = JSON.parse(ran.find { |argv, _| argv.include?("create") }.last[:stdin])
    assert_equal ["MaintenanceWindow", ["worker1"]], [window["kind"], window.dig("spec", "machines")]
    assert_equal "restart", ran.map(&:first).find { |argv| argv.last == "restart" }.last
  end

  test "restart_pi works while Kubernetes does not" do
    boots = %w[one two]
    shell_answers do |command|
      raise Shell::Failed, "connection refused" if command.start_with?("kubectl")

      command.end_with?("boot-id") ? boots.shift : ""
    end
    assert_equal "done", perform(Actions::RestartPi, { machine: "postgres" }).state
  end

  test "ssh asks one machine for one thing, and checks who it is" do
    ran = shell_answers { "ok" }
    perform(Actions::RestartContainer, { container: "emby" })
    argv = ran.first.first
    assert_equal ["ssh", "handrail@vm.networking.svc.cluster.local", "restart-container emby"], [argv.first, *argv.last(2)]
    assert_includes argv, "StrictHostKeyChecking=yes"
    assert_equal "2222", argv[argv.index("-p") + 1]
  end

  test "check_disk only says that nothing is wrong when that is the answer" do
    { "ok" => "done", "found" => "failed", "failed" => "failed" }.each do |answer, state|
      answers = ["running", answer]
      shell_answers { |command| command.include?("disk-check-state") ? answers.shift : "started" }
      assert_equal state, perform(Actions::CheckDisk, { machine: "worker1", kind: "files" }).state, answer
    end
  end

  test "stop_namespace leaves Handrail alone" do
    namespace_has(object("handrail", spec: { replicas: 1 }), object("syncthing", uid: "a", spec: { replicas: 2, selector: { matchLabels: { app: "syncthing" } } }))
    # One that is ending still counts
    pods = stub_request(:get, "#{url(:kubernetes)}/api/v1/namespaces/apps/pods?labelSelector=app=syncthing")
           .to_return(json(items: [object("x", status: { phase: "Running" })]), json(items: []))
    ran = shell_answers
    command = perform(Actions::StopNamespace, { namespace: "apps" })
    assert_equal ["done", nil], [command.state, command.error]
    assert_equal ["syncthing"], ran.map { |argv, _| argv[3] }
    assert_equal({ "replicas" => 2, "uid" => "a" }, command.steps.first.changed["syncthing"].except("at"))
    assert_equal command.steps.first.changed, command.to_row[:steps].first[:changed]
    assert_requested pods, times: 2
  end

  test "stop_namespace does not claim to have stopped nothing" do
    namespace_has(object("syncthing", spec: { replicas: 0 }))
    assert_equal ["failed", "No eligible deployments request more than zero replicas."], perform(Actions::StopNamespace, { namespace: "apps" }).then { |command| [command.state, command.error] }
  end

  test "start_namespace leaves off what the operator stopped" do
    stopped("full" => [1, "u1"], "fine" => [1, "u2"])
    namespace_has(object("full", uid: "u1", spec: { replicas: 0 }), object("fine", uid: "u2", spec: { replicas: 0 }), object("on", spec: { replicas: 1 }))
    tested "Safe", 1.minute.ago
    kubernetes_has("/apis/homecloud.internal/v1alpha1/namespaces/apps/volumebudgets", { items: [object("full", status: { stopped: ["full"] })] })
    assert_equal ["fine"], scaled { perform(Actions::StartNamespace, { namespace: "apps" }) }
  end

  test "start_namespace starts only what Handrail stopped, and says what it cannot give back" do
    stopped("two" => [2, "u1"], "again" => [1, "old"], "back" => [1, "u4"])
    namespace_has(object("two", uid: "u1", spec: { replicas: 0 }), object("again", uid: "new", spec: { replicas: 0 }),
                  object("by-hand", uid: "u3", spec: { replicas: 0 }), object("back", uid: "u4", spec: { replicas: 1 }))
    tested "Safe", 1.minute.ago
    kubernetes_has("/apis/homecloud.internal/v1alpha1/namespaces/apps/volumebudgets", { items: [] })
    command = nil
    assert_equal ["two"], scaled { command = perform(Actions::StartNamespace, { namespace: "apps" }) }
    assert_match(/Deployment two previously had 2 replicas. Handrail restores one replica/, command.output)
  end

  test "start_namespace wants a safe test from after the stop" do
    stopped("fine" => [1, "u2"])
    namespace_has(object("fine", uid: "u2", spec: { replicas: 0 }))
    { ["Leak", 1.minute.ago] => /no confirmed Safe result/, ["Safe", 1.hour.ago] => /predates the shutdown/ }.each do |(result, time), error|
      tested result, time
      command = nil
      assert_empty(scaled { command = perform(Actions::StartNamespace, { namespace: "apps" }) })
      assert_match error, command.error
    end
  end

  test "what was started again is not started a second time" do
    stopped("fine" => [1, "u2"])
    stopped({ "fine" => [1, "u2"] }, action: Actions::StartNamespace)
    namespace_has(object("fine", uid: "u2", spec: { replicas: 0 }))
    assert_empty Actions::StartNamespace.pending("apps")
  end

  test "restart_exporter waits for a measurement from after the restart" do
    asked = []
    replace(Prometheus, :query) { |query| asked << query; asked.size < 3 ? [] : [Prometheus::Row.new(labels: {}, value: 1.0)] }
    ran = shell_answers { "restarted" }
    assert_equal "done", perform(Actions::RestartExporter, { machine: "postgres" }).state
    assert_equal ["restart-exporter"], ran.map { |argv, _| argv.last }
    assert_match(/timestamp\(.*postgres.*\) > \d+/, asked.last)
    replace(Prometheus, :query) { |_| [] }
    assert_equal "failed", perform(Actions::RestartExporter, { machine: "postgres" }).state
  end

  test "patching starts what the CronWorkflow says, once" do
    spec = { entrypoint: "all" }
    kubernetes_has("/apis/argoproj.io/v1alpha1/namespaces/argo/cronworkflows/patching", { spec: { workflowSpec: spec } })
    running = object("patching-1", creationTimestamp: "2027-01-01T00:00:00Z", status: { phase: "Running", progress: "1/9" })
    kubernetes_has("/apis/argoproj.io/v1alpha1/namespaces/argo/workflows", { items: [] }, { items: [running] })
    ran = shell_answers
    assert_equal "done", perform(Actions::StartPatching).state
    assert_equal spec.deep_stringify_keys, JSON.parse(ran.first.last[:stdin])["spec"]
    assert_equal "A patch workflow is already running.", perform(Actions::StartPatching).error
  end

  test "silence_alert silences exactly that alert" do
    alerts_are([raw_alert("X", { node: "worker1" }, fingerprint: "aa"), raw_alert("Y", fingerprint: "bb")])
    silence = stub_request(:post, "#{url(:alertmanager)}/api/v2/silences").to_return(json({}))
    assert_equal "done", perform(Actions::SilenceAlert, { fingerprint: "aa" }).state
    assert_requested(silence.with { |request| JSON.parse(request.body)["matchers"].map { |matcher| matcher.values_at("name", "value") }.sort == [%w[alertname X], %w[node worker1], %w[severity warning]] })
  end

  private

  def namespace_has(*items) = kubernetes_has("/apis/apps/v1/namespaces/apps/deployments", { items: })
  def tested(result, time) = kubernetes_has("/apis/homecloud.internal/v1alpha1/namespaces/apps/vpnegresses/vpn", object("vpn", status: { result:, testedAt: time.utc.iso8601 }))

  # As after a command of 10 minutes ago. { name => [replicas, uid] }
  def stopped(what = {}, action: Actions::StopNamespace, **more)
    command = Command.new(action:, params: { namespace: "apps" })
    command.steps.first.changed = what.merge(more.stringify_keys).transform_values { |replicas, uid| { "replicas" => replicas, "uid" => uid, "at" => 10.minutes.ago.utc.iso8601 } }
    command.finish("done")
    Commands.instance_variable_get(:@all)[command.id] = command
  end

  def scaled
    ran = shell_answers
    yield
    ran.select { |argv, _| argv[1] == "scale" }.map { |argv, _| argv[3] }
  end

  test "each recovery command starts after a blank line" do
    shell_answers { "ok\n" }
    deployments_run
    command = perform(Actions::RestartService, { service: "vpn/gluetun" })
    assert_includes command.output, "ok\n\n$ kubectl rollout status"
  end
end
