# Synthetic diagnostics only. Times are relative to the simulated action.
class Scenario
  class SampleAlert < Alert
    def headline = title
    def summary = message
  end

  DATA = {
    "a1" => ["DnsFailover", "DNS unavailable", { "service" => "Pi-hole", "node" => "worker2" }, "P1", 9,
      "Fail over to worker1", "DNS restored", "DNS queries answered", "%",
      "The switch responds. The only Pi-hole pod was on worker2, which is down. Route DNS to the standby on worker1.",
      "Pi-hole now answers on worker1. The original host, worker2, is still down.",
      ["Checking standby on worker1", "Pi-hole ready on worker1", "Switching the DNS endpoint", "UDP and TCP probes passed", "30/30 DNS replies received"]],
    "b2" => ["HeartbeatNotReceived", "VM heartbeat missing", { "service" => "Tailscale" }, "P2", 14,
      "Restart Tailscale", "Heartbeat restored", "Heartbeat delay", " s",
      "The VM is online. The Tailscale connector between Alertmanager and the VM has stopped.",
      "The connector is ready. The VM received three consecutive heartbeat messages.",
      ["Restarting networking-tailscale", "Waiting for the new pod", "Tailnet connected", "Heartbeat received", "Three probes passed"]],
    "c3" => ["DiskMissing", "SSD mount missing", { "node" => "master", "mount" => "/mnt/ssd" }, "P2", 22,
      "Remount SSD", "SSD mounted", "Disk writes", " MB/s",
      "The master detects the SSD, but /mnt/ssd is missing. Two backup jobs are waiting.",
      "The mount is writable again. Kubernetes is ready and both backups resumed.",
      ["Checking disk UUID on master", "Mounting /mnt/ssd", "ext4 mounted read-write", "Write test passed", "2 backup jobs resumed"]],
    "e5" => ["Expiring", "VPN key expires in 3 days", { "namespace" => "vpn", "name" => "protonvpn" }, "P2", 27,
      "Simulate key rotation", "VPN key verified", "Key lifetime remaining", " days",
      "Gluetun is connected. Replace the cluster WireGuard key before it expires to avoid interrupting VPN traffic.",
      "The replacement passed the tunnel check. The previous key can now be retired at Proton.",
      ["Validating example key", "Vaultwarden item updated", "ExternalSecret synchronized", "Gluetun reconnected", "Tunnel verification passed"]],
    "f6" => ["Expiring", "Grafana password rotation due", { "namespace" => "monitoring", "name" => "grafana-admin" }, "P3", 41,
      "Simulate generation", "Password rotation verified", "Password age", " days",
      "The Grafana admin password reached its rotation window. Vault sync is ready.",
      "The generated password was saved in the sample vault and a test sign-in succeeded.",
      ["Generating sample password", "Vaultwarden item updated", "Grafana secret synchronized", "Deployment ready", "Test sign-in succeeded"]],
    "d4" => ["FailedLogins", "7 failed Grafana sign-ins", { "page" => "Grafana", "ip" => "100.76.1.2" }, "P3", 32,
      "Sign out guest-laptop", "Device signed out", "Failed requests per minute", "",
      "Traefik recorded seven failed sign-ins from guest-laptop over Tailscale. None succeeded.",
      "The device is offline. No new attempts reached Grafana after sign-out.",
      ["Checking device identity", "Expiring guest-laptop session", "Waiting for disconnect", "Device offline", "No further login attempts"]]
  }.freeze

  SUMMARIES = {
    "a1" => "Pi-hole lost its only active host.",
    "b2" => "The Tailscale connector stopped responding.",
    "c3" => "Two backups are waiting for /mnt/ssd.",
    "e5" => "The cluster WireGuard key needs renewal.",
    "f6" => "The admin credential reached its rotation window.",
    "d4" => "No successful login from guest-laptop."
  }.freeze

  attr_reader :id, :alert, :started, :elapsed, :log, :finding, :description, :results

  def initialize(id, start, quiet = false, epoch = Time.current)
    @id = id
    name, title, labels, priority, age, @action, done, metric, unit, before, after, lines = DATA.fetch(id)
    @started = Time.zone.at(start) if start
    @elapsed = start ? (Time.current - @started).to_i : -1
    @log = lines.first([(@elapsed / 2) + 1, 0].max).each_with_index.map { |text, i| "#{(@started + 2*i).strftime('%H:%M:%S')}  #{text}" }
    @finding = finished? ? done : start ? "Verifying recovery" : "Diagnostic findings"
    @description = finished? ? after : start ? "The simulation is running. The map updates as each check reports back." : before
    @alert = SampleAlert.new(name:, title:, fingerprint: id, labels: labels.merge("priority" => priority), message: finished? ? done : SUMMARIES.fetch(id),
      starts_at: epoch - age.minutes, ends_at: finished? ? @started + 8 : nil, silenced: quiet)
    @results = {}
    check_services
    chart(metric, unit)
  end

  def rotation
    case id
    when "e5" then RotationGuide.new("replace_vpn_key", "protonvpn-wireguard-cluster", { "Open Proton VPN" => RotationGuide::PROTON })
    when "f6" then RotationGuide.new("new_password", "grafana-login")
    end
  end

  def primary
    return if @started
    states = results.transform_values(&:state)
    case id
    when "a1" then :host if states.slice(:switch, :host, :standby, :dns) == { switch: :ok, host: :bad, standby: :ok, dns: :bad }
    when "b2" then :tailnet if states[:on] == :ok && states[:tailnet] == :bad && states[:last] == :bad
    when "c3" then :mounted if states[:mounted] == :bad && states[:power] == :ok
    when "e5", "f6" then :expires if states[:expires] == :bad && states[:known] == :ok && states[:vault] == :ok
    when "d4" then :requests if states[:requests] == :bad && states[:device] == :ok && states[:got_in] == :ok
    end
  end

  def action
    @action if primary
  end

  def dependency(key)
    return unless %i[bad waiting].include?(results[key].state)
    case key
    when :dns then "Waiting for a healthy DNS host."
    when :last then "Rechecked when the connector is ready."
    when :ready then "Kubernetes needs the SSD mounted first."
    when :host then "DNS has moved to worker1. Check worker2’s power and LAN cable." if finished?
    end
  end

  def finished? = elapsed >= 8

  def check(key, label, state, text)
    @results[key] = Checks::Result.new(label:, state:, text:)
  end

  def check_services
    switched = elapsed >= 4
    verified = elapsed >= 6
    case id
    when "a1"
      check(:switch, "LAN switch", :ok, "Management probe · 1 ms")
      check(:host, "DNS host worker2", :bad, "No heartbeat or response to a peer ping")
      check(:standby, "Standby host worker1", :ok, switched ? "Serving DNS" : "Standby ready")
      check(:dns, "Pi-hole · UDP and TCP 53", verified ? :ok : switched ? :waiting : :bad, verified ? "30 of 30 replies" : switched ? "Testing new route" : "Timeout")
    when "b2"
      check(:sender, "Alertmanager", :ok, "Sending every 30 seconds")
      check(:tailnet, "Tailscale connector", switched ? :ok : started ? :waiting : :bad, switched ? "Connected" : started ? "Restarting" : "No ready replicas")
      check(:on, "VM", :ok, "Host reachable from the LAN")
      check(:receiver, "Heartbeat receiver log", :info, verified ? "Heartbeat received" : "Waiting for heartbeat")
      check(:last, "Last heartbeat", verified ? :ok : :bad, verified ? "Received just now" : "14 minutes ago")
    when "c3"
      check(:power, "Power supply", :ok, "No undervoltage events")
      check(:mounted, "Mount point", switched ? :ok : :bad, switched ? "Mounted read-write" : "/mnt/ssd is missing")
      check(:ready, "Kubernetes", verified ? :ok : :waiting, verified ? "Ready" : "Waiting for disk")
    when "e5", "f6"
      check(:vault, "Vaultwarden sync", :ok, "Connected")
      check(:known, id == "e5" ? "Vault item protonvpn-wireguard-cluster" : "Vault item grafana-login", :ok, switched ? "New version synchronized" : "Item found")
      check(:expires, "Rotation window", verified ? :ok : started ? :waiting : :bad,
            verified ? "Renewed" : started ? "Verifying replacement" : id == "e5" ? "3 days remaining" : "Password is 90 days old")
      check(:works, "Gluetun tunnel", switched && !verified ? :waiting : :ok, verified ? "New key accepted" : switched ? "Reconnecting" : "Connected") if id == "e5"
    when "d4"
      check(:device, "Device guest-laptop", :ok, switched ? "Tailscale, offline" : "Tailscale, online now")
      check(:requests, "Traefik access log", verified ? :ok : :bad, verified ? "No new failures" : "7 × POST /login · HTTP 401")
      check(:got_in, "Grafana", :ok, "No successful login")
    end
  end

  def map
    return unless id == "a1"

    active = elapsed >= 4
    vertex = ->(key, name, kind, status) do
      IncidentMap::Node.new(key:, name:, kind:, status:, state: results.fetch(key).state)
    end
    peers = IncidentMap::Group.new(:paths, nil, [
      vertex.call(:host, "worker2", :server, "Down"),
      vertex.call(:standby, "worker1", :server, active ? "Active" : "Standby").with(state: active ? :ok : :info)
    ])
    IncidentMap::Group.new(:route, nil, [vertex.call(:switch, "LAN switch", :switch, "Online"),
      peers, vertex.call(:dns, "Pi-hole", :dns, elapsed >= 6 ? "Serving" : active ? "Checking" : "Timeout")])
  end

  def chart(metric, unit)
    # Show a close-up of the action and the measured recovery.
    now = (started || Time.current).to_i
    values = case id
             when "a1" then [100,100,99,100,100,99] * 3 + [97,90,65,32,6] + [0] * 17
             when "b2" then [3,5,2,1,5,2,4,2,2,1] + (1..30).map { |n| n * 28 }
             when "c3" then [12,14,12,15,10,16,11,19,15,17,13,14,9,12,18,11,14,12,15,4] + [0] * 20
             when "e5" then Array.new(40) { |index| 42 - index }
             when "f6" then Array.new(40) { |index| 51 + index }
             when "d4" then [0,0,0,1,0,0,2,0,0,0,0,1,0,0,1,0,0,1,0,1] * 2
             end
    tail = { "a1" => [0,0,0,15,85,100,100,100,100], "b2" => [840,840,840,800,320,8,4,2,1],
             "e5" => [3,3,3,3,365,365,365,365,365], "f6" => [90,90,90,90,0,0,0,0,0],
             "c3" => [0,0,0,2,11,19,14,21,18], "d4" => [1,0,0,0,0,0,0,0,0] }.fetch(id)
    step = rotation ? 86400 : (started ? 1 : 30)
    points = values.each_with_index.map { |value, n| [now - (40-n)*step, value] }
    tail.first(started ? elapsed.clamp(0,8)+1 : 0).each_with_index { |value, n| points << [now+n, value] }
    line = Checks::Graph::Line.new(name: nil, points:, unit:, step: step, digits: 0, from: points.first.first,
      to: points.last.first, mark: started && now)
    key = { "d4" => :tried, "c3" => :written, "b2" => :delay }.fetch(id, :chart)
    @results[key] = Checks::Result.new(label: metric, state: :info, graph: [line])
  end
end
