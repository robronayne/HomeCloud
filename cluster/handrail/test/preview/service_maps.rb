# Simulated maps built from the same check definitions as incident details.
# Construct the checks to discover applicable targets, but never execute them.
module ServiceMaps
  EXAMPLES = [
    ["Cluster heartbeat", "HeartbeatNotReceived", {}, { tailnet: :bad, last: :bad }],
    ["VM update", "VMUpdateFailed", {}, { updated: :bad }],
    ["Failed sign-ins · Tailscale", "FailedLogins", { page: "grafana", ip: "100.76.1.2" }, { device: :ok, got_in: :bad }],
    ["Failed sign-ins · local", "FailedLogins", { page: "grafana", ip: "192.168.1.20" }, { device: :info, got_in: :bad }],
    ["Cordoned node", "PiOutOfService", { node: "worker1" }, { open: :waiting }],
    ["Pi metrics unavailable", "PiDown", { node: "worker2" }, { answers: :bad, exporter: :bad, network: :ok, ssh: :info }],
    ["High Pi temperature", "PiHot", { node: "worker1" }, { cool: :bad }],
    ["Kubernetes node unavailable", "KubernetesDown", { node: "master" }, { ready: :bad, full: :bad }],
    ["Missing drive", "DiskMissing", { node: "master", mount: "/mnt/ssd" }, { mounted: :bad, ready: :waiting }],
    ["Disk health", "DiskReadOnly", { node: "master" }, { writable: :bad, writes: :bad }],
    ["File integrity", "FilesDamaged", { node: "worker1" }, { count: :bad, files: :bad }],
    ["Low disk space", "DiskAlmostFull", { node: "master", mountpoint: "/mnt/ssd" }, { full: :bad }],
    ["Volume budget", "VolumeOverLimit", { namespace: "monitoring", claim: "grafana" }, { budget: :bad }],
    ["VPN egress", "VpnLeak", { namespace: "vpn" }, { leak: :bad, locked: :bad }],
    ["Handrail database", "HandrailNoDatabase", {}, { database: :bad, postgres: :bad }],
    ["Cluster service", "OperatorDown", {}, { pods: :bad }],
    ["VM backup", "BackupFailed", { backup: "VM" }, { worked: :bad }],
    ["Vaultwarden backup", "BackupFailed", { backup: "Vaultwarden" }, { vpn: :bad, worked: :bad }],
    ["Master backup", "BackupLate", { backup: "Kubernetes" }, { recent: :bad }],
    ["Restore test", "RestoreTestFailed", { test: "actual" }, { worked: :bad }],
    ["Certificate renewal", "CertificateNotRenewed", { namespace: "monitoring", name: "grafana-tls" }, { certificate: :bad }],
    ["Credential rotation", "Expiring", { namespace: "monitoring", name: "grafana-admin" }, { expires: :bad }],
    ["VPN credential", "CredentialNotWorking", { namespace: "vpn", name: "protonvpn" }, { works: :bad }],
    ["Log ingestion and retention", "OldLogsNotDeleted", {}, { deleted: :unknown }],
    ["Cluster patching", "PatchingStopped", {}, { patching: :bad, open: :waiting }],
    ["Host patching", "PatchFailed", { node: "worker1" }, { patched: :bad }],
    ["HomeService setup", "HomeServiceIncomplete", { namespace: "monitoring", name: "grafana" }, { service: :bad }],
    ["Falco activity", "SuspiciousActivity", { rule_name: "Terminal shell" }, {}]
  ].freeze

  def self.layout(example)
    title, name, labels, states = example
    alert = Alert.new(name:, labels: labels.stringify_keys, title:, fingerprint: "sample",
                      starts_at: Time.current, ends_at: nil, silenced: false, message: title)
    results = Responses.for(alert).checks.transform_values do |check|
      state = case check
              when Checks::Log, Checks::Machine, Checks::Reading, Checks::Graph, Checks::Kubectl, Checks::LogVolume then :info
              else :ok
              end
      Checks::Result.new(state:, label: "Sample")
    end
    states.each { |key, state| results[key] = results.fetch(key).with(state:) }
    results[:device] = results[:device].with(label: "Guest laptop") if results[:device]&.state == :ok
    IncidentMap.new(alert, results).layout
  end
end
