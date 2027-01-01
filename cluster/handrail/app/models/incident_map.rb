# A map groups related checks. Only a diagnostic can supply a status.
class IncidentMap
  Node = Data.define(:name, :kind, :state, :status, :key)
  Group = Data.define(:type, :title, :children) do
    def nodes
      [title, *children].flat_map do |item|
        case item
        when Node then [item]
        when Group then item.nodes
        else []
        end
      end
    end
  end

  STATUS = { ok: "Healthy", bad: "Failed", waiting: "Pending", loading: "Checking", unknown: "Unknown", info: "Observed" }.freeze

  def initialize(alert, results)
    @alert, @results = alert, results
    @response = Responses.for(alert)
  end

  def layout
    machine = @alert.machine || (label("instance")&.start_with?("vm") ? "vm" : "Host")
    name = label("name") || label("service") || "Service"
    case @response&.key
    when "heartbeat_lost"
      area("Tailscale network",
        link(area("Kubernetes", node("Alertmanager", :bell, :sender, info: "Sender log"),
                                node("Tailscale connector", :vpn, :tailnet, ok: "Available", bad: "Unavailable")),
             windows(node("Receiver", :terminal, :receiver, info: "Receiver log"),
                     node("Heartbeat", :activity, :last, bad: "Overdue", ok: "Received"), metrics: :on)))
    when "vm_update_failed"
      link(windows(pair(node("Root filesystem", :disk, :space, bad: "Low space"), node("Update journal", :files, :log)),
                   node("Docker services", :deploy, :updated, ok: "Updated", bad: "Update failed"), metrics: :on),
           node("Uptime Kuma", :globe, :services, ok: "Monitors up", bad: "Monitor down"))
    when "failed_logins"
      sign_ins
    when "pi_paused"
      area("Kubernetes", node("Scheduler", :scheduler, :paused, info: "Scheduling history"),
        area("Node #{machine}", pair(node("Ready condition", :server, :ready, ok: "Ready", bad: "Not ready"),
                                    node("Scheduling", :scheduler, :open, ok: "Schedulable", waiting: "Cordoned")),
             node("Assigned pods", :boxes, :pods, ok: "Ready", bad: "Not ready")))
    when "pi_down"
      area(network,
        pair(area("Peer Pi", node("Peer metrics", :server, :others), node("Ping probe", :network, :network, bad: "No reply", ok: "Reply")),
             area(host(machine), node("SSH", :terminal, :ssh, info: "Reachable"), node("node_exporter", :activity, :exporter))))
    when "pi_hot"
      area("Raspberry Pi · #{machine}",
        pair(area("Compute", node("CPU load", :processor, :busy, bad: "High"), node("Pod CPU usage", :boxes, :pods)),
             area("Cooling", node("Temperature", :server, :cool, bad: "Hot"), node("Fan PWM", :fan, :fan))))
    when "kubernetes_down"
      fork(node("Node readiness · #{machine}", :cluster, :ready, ok: "Ready", bad: "Not ready"),
        area("Host checks", node("Supply voltage", :server, :power), node("SSH health", :terminal, :health),
             node("Root disk", :disk, :full, bad: "Low space"), optional("SSD", :disk, :drive)),
        area("Kubernetes", node("Node table", :cluster, :nodes_wide), optional("Assigned pods", :boxes, :kubectl),
             node("k3s journal", :files, :log)))
    when "drive_missing"
      area("Node #{machine}", node("Supply voltage", :server, :power, bad: "Low voltage"),
        area(label("mount") || (machine == "master" ? "SSD" : "Storage"),
             pair(node("Mount state", :disk, :mounted, bad: "Missing", ok: "Mounted"),
                  optional("Write activity", :activity, :written) || optional("Mount history", :activity, :mount_history))),
        optional("Kubernetes readiness", :cluster, :ready))
    when "disk_failing"
      area("Storage host · #{machine}",
        pair(node("Supply voltage", :server, :power), node("Drive mounts", :disk, :mounted)),
        optional("SSD health", :disk, :healthy),
        area("Filesystem", pair(node("Write access", :lock, :writable, bad: "Read only"), node("Write test", :activity, :writes)),
             disk_check))
    when "files_damaged"
      pair(area("Prometheus", node("Damaged files", :disk, :count, bad: "Damage detected"), node("Voltage alarms", :server, :power)),
           area("SSH", node("Scan output", :files, :files), node("Disk journal", :terminal, :log)))
    when "space_low"
      pair(area("Capacity · #{machine}", node("Usage and free space · #{@response.mount}", :disk, :full, bad: "Low space", unknown: "Not measured")),
           area("Growth", node("Last hour", :activity, :lately), node("Last 7 days", :server, :grew), optional("Largest volumes", :boxes, :volumes)))
    when "volume_full"
      fork("Persistent volume claim · #{label('claim') || 'Volume'}",
        area("Capacity", node("Usage", :disk, :used), node("Soft and hard limits", :gauge, :limits), node("Soft limit", :disk, :budget, bad: "Exceeded")),
        area("Enforcement", node("Measurement", :activity, :measured), node("Workload status", :boxes, :running, bad: "Stopped")))
    when "vpn_leak"
      area("Kubernetes",
        area("Protected namespace · #{label('namespace') || 'VPN'}",
             pair(node("Deployments", :boxes, :running), node("Egress policy", :lock, :locked, ok: "Locked"))),
        pair(node("Cilium", :vpn, :cilium), node("Gluetun", :vpn, :vpn, bad: "Down")),
        node("Leak test", :globe, :leak, ok: "Safe", bad: "Leak"))
    when "handrail_trouble"
      bridge(node("Database Connection", nil, :database),
        area("Application", node("Handrail", :boxes, :database, bad: "Disconnected", ok: "Connected"), node("Deployments", :deploy, :kubectl)),
        area("Database host", node("Host metrics", :server, :pi, ok: "Available", bad: "No metrics"), node("PostgreSQL", :database, :postgres)))
    when "service_down"
      area("Kubernetes",
        pair(area("Flux", node("Helm releases", :deploy, :deployed)), area("Nodes", cluster_nodes(:nodes))),
        area("Workload · #{@response.what || name}", pair(node("Pod readiness", :activity, :pods), node("Service log", :boxes, :log))))
    when "backup_failed"
      backup
    when "restore_test_failed"
      link(node("Backup status", :cloud, :backup),
           windows(pair(node("Restore test log", :files, :log), node("Test result", :activity, :worked)), optional("Test age", :gauge, :recent, bad: "Overdue")))
    when "certificate_not_renewed"
      fork("Certificate renewal · #{name}",
        area("Controller", node("Controller rollout", :cert, :manager), node("Error log", :files, :log)),
        area("Certificate", node("Readiness", :cert, :certificate), node("Days remaining", :activity, :left)))
    when "key_rotation"
      rotation(name)
    when "logs_trouble"
      area("Monitoring",
        area(node("Loki", :database, :loki), pair(node("Ingestion", :proxy, :rate), node("Retention", :activity, :deleted))),
        node("Top log sources", :server, :who))
    when "patching_failed"
      patching(machine)
    when "setup_incomplete"
      area("Kubernetes",
        area("HomeService · #{name}", pair(node("Ready condition", :server, :service), optional("Resource status", :cluster, :kubectl))),
        pair(node("Operator log", :boxes, :log), node("Uptime Kuma", :gauge, :kuma)))
    when "suspicious_activity"
      pair(area("Detection", node("Rule matches", :activity, :often), node("Falco events", :lock, :events)),
           area("Correlated activity", node("SSH logins", :terminal, :logins), node("Pod creation", :boxes, :deployed)))
    else
      link(node("Handrail", :activity, nil), node(@alert.name, :book, nil))
    end
  end

  private

  def label(key) = @alert.labels[key].presence

  def node(name, kind, key, **status)
    result = @results[key]
    state = result&.state || :unknown
    status[:info] ||= "View graph" if result&.graph.present?
    Node.new(name:, kind:, state:, status: status.fetch(state, STATUS.fetch(state)), key:)
  end

  def optional(name, kind, key, **status)
    node(name, kind, key, **status) if @results.key?(key)
  end

  def area(title, *children) = Group.new(:area, title, children.compact)
  def pair(left, right) = right ? Group.new(:pair, nil, [left, right]) : left
  def link(left, right) = Group.new(:link, nil, [left, right])
  def bridge(title, left, right) = Group.new(:bridge, title, [left, right])
  def fork(title, left, right) = Group.new(:fork, title, [left, right])

  def windows(*children, metrics: nil)
    title = metrics ? node("WSL 2 VM", :vm, metrics, ok: "Metrics up", bad: "No metrics") : "WSL 2 VM"
    area("Windows PC", area(title, *children))
  end

  def sign_ins
    ip = label("ip")
    requests = node("Traefik requests", :proxy, :requests, info: "Access log")
    outcome = node("Login response · #{label('page') || 'Sign-in'}", :lock, :got_in, ok: "No later success", bad: "Possible sign-in")
    if @response.tailnet
      device = @results[:device]
      client = node(device&.state == :ok ? device.label : "Device lookup", :device, :device, ok: "Identified", bad: "Not found")
      client = client.with(state: :bad, status: "Offline") if device&.text.to_s.end_with?(", offline")
      source = Node.new(ip, :vpn, :info, "Source IP", nil)
      pair(area("Client evidence", source, client), area("Authentication", node("HTTP 4xx Rate", :activity, :tried), requests, outcome))
    else
      bridge("Sign-In Attempts", area("Source network", node(ip || "Client", :device, :device, info: "Local address")),
             area("Access log", requests, outcome))
    end
  end

  def disk_check
    case @alert.name
    when "DiskNotChecked" then node("Check schedule", :scheduler, :recent, bad: "Overdue")
    when "DiskErrors" then node("Error counters", :gauge, :errors)
    when "DiskErrorLogged" then node("Disk journal", :files, :log)
    end
  end

  def backup
    last = node("Last success", :cloud, :last)
    result = node("Job result", :activity, :worked, ok: "Succeeded")
    age = optional("Backup age", :scheduler, :recent, bad: "Overdue")
    case @response.job
    when "vault"
      link(area("Kubernetes", pair(area("Vault namespace", node("Vaultwarden job", :vault, :log)),
                                   area("VPN namespace", node("Gluetun", :vpn, :vpn)))),
           area("S3 backup", result, last, age))
    when %r{\Amaster/}
      link(area("Node master", pair(result, node("Journal", :server, :log))), area("S3 backup", last, age))
    else
      link(windows(pair(node("VM metrics", :vm, :vm, ok: "Available", bad: "No metrics"), node("Backup log", :disk, :log))),
           area("S3 backup", pair(last, result), age))
    end
  end

  def rotation(name)
    sync = node("Vault sync", :vault, :vault)
    known = node("Expiry metadata", :key, :known, ok: "Known")
    due = node("Rotation reminder", :activity, :expires, bad: "Due", ok: "Not due")
    target = optional("Cluster key verification", :vpn, :works, bad: "Rejected") || optional("VM address comparison", :vpn, :address)
    return pair(area("Rotation checks", sync, known, due), area("Target checks", target)) if target

    area("Credential lifecycle", sync, area("ExpiringCredential · #{name}", pair(known, due)))
  end

  def patching(machine)
    workflow = node("Latest workflow", :deploy, :patching)
    log = node("Workflow log", :files, :log)
    if @results.key?(:patched)
      pair(area(machine == "vm" ? "WSL 2 VM" : "Host · #{machine}", node("Patch journal", :files, :machine),
                node("Patch result", machine == "vm" ? :vm : :server, :patched), node("Last success", :activity, :late)),
           area("Workflow", workflow, log, node("Cordoned nodes", :scheduler, :progress)))
    else
      pair(area("Argo", workflow, log),
           area("Cluster status", cluster_nodes(:pis), node("Scheduling", :scheduler, :open, waiting: "Cordoned"),
                node("Pods", :boxes, :services), node("VPN tests", :vpn, :safe)))
    end
  end

  def cluster_nodes(key)
    check = @results[key]
    return node("Node readiness", :server, key) unless check&.state == :bad && check.lines.present?

    failed = check.lines.map { |name| node(name, :server, key, bad: "Not ready") }
    failed.one? ? failed.first : Group.new(:stack, nil, failed)
  end

  # A failed ping to one target does not imply a LAN failure when the other Pis respond.
  def network
    probe = node("Home LAN", :switch, :network, ok: "Works")
    return probe unless probe.state == :bad
    return probe.with(state: :ok, status: "Works") if @results[:others]&.state == :ok

    probe.with(status: "Check switch")
  end

  def host(machine)
    probe = node(machine, :server, :answers, bad: "No metrics")
    return probe unless probe.state == :bad
    return probe.with(state: :waiting, status: "Reachable") if @results[:ssh]&.state == :info
    return probe.with(status: "Down") if @results[:network]&.state == :bad && @results[:ssh]&.state == :unknown
    probe
  end
end
