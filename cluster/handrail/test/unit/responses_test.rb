require_relative "../test_helper"

# What is recommended for each result. The whole way, from the alert rule to the repair, is tested in sim/
class ResponsesTest < ActiveSupport::TestCase
  def result(state, text = nil, *lines) = Checks::Result.new(state:, label: "A check", text:, lines:)

  def decide(alert, **results)
    response = Responses.for(alert)
    IncidentDecision.new(response, response.checks.transform_values { result(:ok) }.merge(results))
  end

  def fixes(decision) = decision.fixes.transform_values { |button| [button.action.key, button.params] }

  # Long enough ago that Prometheus has looked again
  def worked(alert, action, state: "done", ago: 5.minutes, **params)
    command = Command.new(action:, params:, incident: [alert.fingerprint, alert.starts_at])
    command.finish(state)
    command.instance_variable_set(:@finished_at, ago.ago)
    Commands.instance_variable_get(:@all)[command.id] = command
    command
  end

  test "a button whose target is always refused is not shown" do
    crashing = { pods: result(:bad, "1 do not", "homecloud/homecloud-operator-1-2: CrashLoopBackOff") }
    assert_empty decide(alert("OperatorDown"), **crashing).fixes
    assert_empty decide(alert("SecurityServiceDown", what: "kyverno"), **crashing).fixes
    assert_empty decide(alert("CertificateNotRenewed", name: "a", namespace: "b"), manager: result(:bad)).fixes
  end

  test "it is shown once the settings allow it" do
    replace(Settings, :[]) { |key| key == :restart ? { homecloud: ["homecloud-operator"] } : all[key] }
    assert_equal({ pods: ["restart_service", { service: "homecloud/homecloud-operator" }] }, fixes(decide(alert("OperatorDown"), pods: result(:bad))))
  end

  test "a list that Kubernetes does not give shows no button" do
    stub_request(:get, /externalsecrets/).to_timeout
    assert_empty decide(alert("ExpiryUnknown", name: "tailscale-auth", namespace: "networking"), known: result(:bad)).fixes
  end

  test "after a fix that worked comes the next one, only for this occurrence" do
    damaged = alert("FilesDamaged", node: "worker2")
    found = { files: result(:bad, "Damaged (system): /usr/bin/less"), count: result(:bad) }
    assert_equal "repair_files", decide(damaged, **found).fixes[:files].action.key
    worked(damaged, Actions::RepairFiles, state: "failed", machine: "worker2")
    assert_equal "repair_files", decide(damaged, **found).fixes[:files].action.key
    worked(damaged, Actions::RepairFiles, machine: "worker2")
    assert_equal ["check_disk", { machine: "worker2", kind: "files" }], fixes(decide(damaged, **found))[:files]
    again = alert("FilesDamaged", { node: "worker2" }, starts_at: 1.minute.ago)
    assert_equal "repair_files", decide(again, **found).fixes[:files].action.key
  end

  test "the only fix there is can be tried again" do
    down = alert("KubernetesDown", node: "worker2")
    found = { ready: result(:bad), health: result(:info, nil, "load average: 0.1") }
    worked(down, Actions::RestartKubernetes, node: "worker2")
    assert_equal "restart_kubernetes", decide(down, **found).fixes[:ready].action.key
  end

  test "checks from before the end of a command are asked again" do
    paused = alert("PiOutOfService", node: "worker2")
    diagnosis = Diagnosis.new(Responses.for(paused))
    asked = Hash.new(0)
    diagnosis.response.checks.each { |key, check| check.define_singleton_method(:look) { asked[key] += 1; ok } }
    settle = -> { diagnosis.refresh; 100.times { diagnosis.instance_variable_get(:@entries).each_value.any?(&:running) ? sleep(0.01) : break } }
    settle.call
    settle.call
    assert_equal 1, asked[:health]
    worked(paused, Actions::Uncordon, ago: 0.seconds, node: "worker2")
    assert_equal :loading, diagnosis.results[:health].state
    settle.call
    settle.call
    assert_equal 2, asked[:health]
  end

  test "a disk that nobody measures is not cleaned up" do
    { "/" => "worker2:9100", "/mnt/ssd" => "master:9100", "/mnt/media" => "vm:9100" }.each do |mountpoint, instance|
      full = alert("DiskAlmostFull", node: instance.split(":").first, instance:, mountpoint:)
      prometheus_says
      missing = Responses.for(full).checks[:full].result
      assert_equal :unknown, missing.state
      decision = decide(full, full: missing)
      assert_empty decision.fixes
      assert_match(/Filesystem usage is unknown/, decision.verdict.text)
    end
  end

  test "only the disk that has the images is cleaned of them" do
    prometheus_answers(/avail/ => 11, /size/ => 100)
    on = ->(node, mountpoint) { alert("DiskAlmostFull", node:, instance: "#{node}:9100", mountpoint:).then { |full| decide(full, full: Responses.for(full).checks[:full].result) } }
    assert_equal({ full: ["clean_images", { node: "worker2" }] }, fixes(on["worker2", "/"]))
    assert_equal({ full: ["clean_images", { node: "master" }] }, fixes(on["master", "/mnt/ssd"]))
    [%w[master /], %w[postgres /], %w[vm /], %w[vm /mnt/media]].each { |place| assert_empty on[*place].fixes, place.join(" ") }
    assert_no_match(/films/, on["vm", "/mnt/media"].verdict.text)
  end

  test "an exporter that stopped is restarted, and not the Pi" do
    down = alert("PiDown", node: "postgres")
    found = { answers: result(:bad), ssh: result(:info, nil, "load average: 0.1"), network: result(:bad, "ping no") }
    off = found.merge(exporter: result(:bad, "inactive, does not answer"))
    assert_equal({ exporter: ["restart_exporter", { machine: "postgres" }] }, fixes(decide(down, **off)))
    assert_empty decide(down, **found, exporter: result(:ok, "active, answers")).fixes
    # A Pi that does not have the newest script yet
    assert_empty decide(down, **found, exporter: result(:unknown)).fixes
    worked(down, Actions::RestartExporter, machine: "postgres")
    assert_equal "restart_pi", decide(down, **off).fixes[:exporter].action.key
  end

  test "what the exporter says is judged" do
    { "active, answers" => :ok, "active, does not answer" => :bad, "inactive, does not answer" => :bad, "failed, answers" => :bad }.each do |line, state|
      shell_answers { line }
      assert_equal state, Responses.for(alert("PiDown", node: "postgres")).checks[:exporter].result.state, line
    end
  end

  test "nothing is suggested until the effect of a command can be measured" do
    down = alert("PiDown", node: "postgres")
    off = { answers: result(:bad), exporter: result(:bad, "inactive, does not answer") }
    worked(down, Actions::RestartExporter, ago: 20.seconds, machine: "postgres")
    decision = decide(down, **off)
    assert_empty decision.fixes
    assert_equal "restart_exporter", decision.settling.action.key
    assert_raises(Actions::Base::Invalid) { decision.authorize!("restart_exporter", "exporter") }
  end

  test "a stopped namespace is tested, and then started again" do
    leak = alert("VpnLeak", namespace: "apps")
    kubernetes_has("/apis/homecloud.internal/v1alpha1/vpnegresses", { items: [object("vpn", namespace: "apps")] })
    assert_equal "stop_namespace", decide(leak, leak: result(:bad), running: result(:info, "1 would stop: syncthing")).fixes[:leak].action.key
    assert_equal "test_lockdown", decide(leak, leak: result(:bad), running: result(:ok), stopped: result(:info, "syncthing")).fixes[:leak].action.key
    assert_equal({ stopped: ["start_namespace", { namespace: "apps" }] }, fixes(decide(leak, running: result(:ok), stopped: result(:info, "syncthing"))))
    assert_empty decide(leak).fixes
  end

  test "a heartbeat that is back is not without a cause" do
    decision = decide(alert("HeartbeatNotReceived"), delay: result(:info))
    assert_match(/received a cluster heartbeat/, decision.verdict.text)
    assert_empty decision.fixes
  end

  test "no work is moved off a Pi whose temperature nobody measures" do
    hot = alert("PiHot", node: "worker2")
    assert_empty decide(hot, cool: result(:unknown), busy: result(:bad)).fixes
    assert_equal "cordon", decide(hot, cool: result(:bad), busy: result(:bad)).fixes[:busy].action.key
  end

  test "an address that is not ours is not called internal" do
    stranger = alert("FailedLogins", page: "grafana", ip: "203.0.113.9")
    device = Responses.for(stranger).checks[:device].result
    assert_equal :unknown, device.state
    assert_match(/outside the known LAN/, decide(stranger, device:, got_in: result(:unknown)).verdict.text)
    home = alert("FailedLogins", page: "grafana", ip: "192.168.1.9")
    assert_match(/belongs to a local network/, decide(home, device: Responses.for(home).checks[:device].result).verdict.text)
  end

  test "a refused backup can be tried again once the key is right" do
    refused = alert("BackupFailed", backup: "SSD apps backup")
    found = { worked: result(:bad), log: result(:info, nil, "AccessDenied") }
    assert_equal ["back_up_machine", { job: "master/ssd" }], fixes(decide(refused, **found))[:worked]
  end

  test "the numbers that an alert is about are looked at" do
    { "DiskErrors" => [:errors, /filesystem_errors.*read_errors.*bad_sectors/], "VolumeNotMeasured" => [:measured, /volume_measured/] }.each do |name, (key, query)|
      check = Responses.for(alert(name, node: "master", namespace: "apps", claim: "syncthing")).checks[key]
      assert_match query, check.instance_variable_get(:@query)
    end
    worn = decide(alert("DiskErrors", node: "master", disk: "sda"), errors: result(:bad))
    assert_match(/bad sectors/, worn.verdict.text)
    assert_equal ["check_disk", { machine: "master", kind: "write" }], fixes(worn)[:errors]
    assert_match(/describe volumebudget -n apps syncthing/, decide(alert("VolumeNotMeasured", namespace: "apps", claim: "syncthing"), measured: result(:bad), budget: result(:unknown)).verdict.text)
  end

  test "what is only late can be started, although nothing is wrong" do
    late = { late: result(:info, nil, "worker3: 45") }
    assert_equal({ late: ["start_patching", {}] }, fixes(decide(alert("PatchLate", node: "worker3"), **late)))
    assert_equal({ late: ["patch_vm", {}] }, fixes(decide(alert("PatchLate", node: "vm", instance: "vm:9100"), **late)))
    assert_equal({ recent: ["test_restore", { test: "immich" }] }, fixes(decide(alert("RestoreTestLate", test: "Immich"), recent: result(:bad))))
    assert_equal({ recent: ["back_up_machine", { job: "master/ssd" }] }, fixes(decide(alert("BackupLate", service: "SSD"), recent: result(:bad))))
    assert_not_includes Responses.for(alert("BackupFailed", backup: "SSD apps backup")).checks, :recent
  end

  test "a restart in the logs and after patching has the one target that the checks name" do
    flood = { who: result(:info, nil, "grafana: 3.0 MB in 6 hours", "traefik: 1.0 MB in 6 hours") }
    assert_equal({ who: ["restart_service", { service: "monitoring/grafana" }] }, fixes(decide(alert("LogFlood"), **flood)))
    assert_equal({ who: ["restart_container", { container: "emby" }] }, fixes(decide(alert("LogFlood"), who: result(:info, nil, "emby: 9.0 MB in 6 hours"))))
    assert_empty decide(alert("LogFlood"), who: result(:info, nil, "handrail: 9.0 MB in 6 hours")).fixes
    assert_equal({ deleted: ["restart_service", { service: "monitoring/loki" }] }, fixes(decide(alert("OldLogsNotDeleted"), deleted: result(:info, "2 days ago"))))

    stopped = ->(*lines) { decide(alert("PatchingStopped"), log: result(:info), services: result(:bad, "It is broken", *lines)) }
    assert_equal({ services: ["restart_service", { service: "apps/filebrowser" }] }, fixes(stopped.call("apps/filebrowser-5d9c-x2x1: CrashLoopBackOff")))
    assert_empty stopped.call("apps/filebrowser-5d9c-x2x1: Error", "apps/syncthing-5d9c-x2x1: Error").fixes
    assert_empty stopped.call("kube-system/coredns-5d9c-x2x1: Error").fixes
  end

  test "Handrail does not blame a password that nobody measured" do
    assert_match(/no Handrail database metric/, decide(alert("HandrailDown"), database: result(:unknown)).verdict.text)
    kubernetes_has("/apis/external-secrets.io/v1/externalsecrets", { items: [object("handrail-database", namespace: "monitoring")] })
    wrong = decide(alert("HandrailNoDatabase"), database: result(:bad))
    assert_match(/network access and database credentials/, wrong.verdict.text)
    assert_equal({ database: ["sync_secret", { secret: "monitoring/handrail-database" }] }, fixes(wrong))
  end

  test "a full disk is not checked, because that makes no room" do
    assert_empty decide(alert("BackupFailed", backup: "SSD apps backup"), worked: result(:bad), log: result(:info, "No space left on device")).fixes
  end

  test "logged errors on a disk that still works mean that it is wearing out" do
    item = alert("DiskErrorLogged", node: "postgres")
    decision = decide(item, log: result(:bad, "I/O error"))
    assert_match(/near its end of life/, decision.verdict.text)
    assert_equal ["check_disk", { machine: "postgres", kind: "write" }], fixes(decision)[:log]
    assert_no_match(/near its end of life/, decide(item, log: result(:bad), writes: result(:bad)).verdict.text)
  end

  test "a drive that went away for a moment counts as trouble" do
    check = Responses.for(alert("DiskErrorLogged", node: "master")).checks[:log]
    assert_match check.instance_variable_get(:@bad), "kernel: usb 2-1: USB disconnect, device number 2"
  end

  test "the patching can go on once Kubernetes works again, though its log still says why it stopped" do
    found = { log: result(:info, nil, "Gave up after 600 seconds: Kubernetes on worker2"), patched: result(:bad) }
    failed = alert("PatchFailed", node: "worker2")
    assert_equal "restart_kubernetes", decide(failed, **found, pis: result(:bad)).fixes[:pis].action.key
    assert_equal({ patched: ["start_patching", {}] }, fixes(decide(failed, **found, pis: result(:ok))))
  end
end
