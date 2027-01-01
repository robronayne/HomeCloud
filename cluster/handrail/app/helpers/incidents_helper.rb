module IncidentsHelper
  ICONS = {
    vm: "M3 3h18v14H3z M8 21h8 M12 17v4 M7 8l3 3-3 3m6 0h4",
    cluster: "M12 2l9 5-1 11-8 4-8-4L3 7z M12 7v5m0 0-5 3m5-3 5 3 M10 6h4M5 14l2 3m12-3-2 3",
    scheduler: "M4 5h16v15H4z M8 3v5m8-5v5M4 10h16m-11 5 2 2 4-4",
    processor: "M5 5h14v14H5zM9 9h6v6H9zM9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3m14-6h3m-3 6h3",
    fan: "M14 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M10 11C1 1 17 0 14 5l-2 5m2 1c12-4 5 11 2 6l-3-3m-2 0c-3 13-13-1-7-1l6-1",
    files: "M5 3h9l5 5v13H5zM14 3v6h5M9 13h6m-6 4h4",
    switch: "M3 9h18v9H3zM7 13v1m5-1v1m5-1v1 M6 6h12",
    vpn: "M12 2l8 3v6c0 6-4 9-8 11-4-2-8-5-8-11V5z M8 12l3 3 5-6",
    proxy: "M3 7h17l-4-4m4 4-4 4M21 17H4l4-4m-4 4 4 4",
    dns: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M3 12h18M12 3c-5 5-5 13 0 18 5-5 5-13 0-18",
    database: "M4 6a8 3 0 1 0 16 0 8 3 0 1 0-16 0M4 6v12c0 4 16 4 16 0V6M4 12c0 4 16 4 16 0",
    vault: "M3 3h18v18H3zM7 12a4 4 0 1 0 8 0 4 4 0 1 0-8 0 M18 10v4M11 11v2",
    key: "M15 3a6 6 0 1 1-2 11l-7 7H3v-4l7-7a6 6 0 0 1 5-7M16 8h.1",
    cert: "M5 3h14v13H5zM8 7h8M9 11h6M9 16v5l3-2 3 2v-5",
    deploy: "M4 12a8 8 0 0 1 14-5l2 2m0-5v5h-5M20 12a8 8 0 0 1-14 5l-2-2m0 5v-5h5M10 12l2 2 3-4",
    cloud: "M7 18a5 5 0 1 1 0-10 6 6 0 0 1 12 2 4 4 0 0 1 0 8H7M12 16V9m-3 3 3-3 3 3",
    terminal: "M3 4h18v16H3zM7 9l3 3-3 3m6 0h4",
    bell: "M5 10a7 7 0 0 1 14 0l2 6H3zM10 20a2 2 0 0 0 4 0",
    gauge: "M4 18a10 10 0 1 1 16 0H4M12 14l4-6M6 12h1m10 0h1M12 6v1",
    cross: "M6 6l12 12M18 6L6 18",
    muted: "M3 3l18 18M5 7a9 9 0 0 0-1 5l-1 4h13M9 4a7 7 0 0 1 10 6l1 4M10 20a2.5 2.5 0 0 0 4 0",
    settings: "M3 7h4m4 0h10M3 17h10m4 0h4 M11 7a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M17 17a2 2 0 1 1-4 0 2 2 0 1 1 4 0",
    commit: "M2 12h6m8 0h6 M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0",
    inbox: "M3 14l3-10h12l3 10v6H3z M3 14h5l2 3h4l2-3h5",
    book: "M12 6Q8 3 2 5v14q6-2 10 1 4-3 10-1V5q-6-2-10 1v14",
    play: "M6 4l14 8-14 8z", history: "M3 11a9 9 0 1 1 2 7 M3 5v6h6 M12 7v6l3 2",
    server: "M3 3h18v7H3zM3 14h18v7H3z M7 6.5h1M7 17.5h1",
    disk: "M2 14l4-10h12l4 10v6H2z M2 14h20 M6 17h1m3 0h1",
    network: "M9 2h6v5H9zM2 17h6v5H2zM16 17h6v5h-6z M12 7v5 M5 17v-5h14v5",
    boxes: "M12 2l9 5v10l-9 5-9-5V7z M3 7l9 5 9-5 M12 12v10 M7.5 4.5l9 5",
    activity: "M2 12h5l3-9 4 18 3-9h5", device: "M4 4h16v13H4zM2 20h20",
    lock: "M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0v3M12 14v3",
    globe: "M2 12a10 10 0 1 0 20 0 10 10 0 1 0-20 0 M2 12h20M12 2q-9 10 0 20 9-10 0-20",
    right: "M9 6l6 6-6 6", back: "M15 6l-6 6 6 6", check: "M4 12l5 5L20 6",
    search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0 M15 15l6 6",
    reset: "M3 5v6h6 M3 11a9 9 0 1 1 2 7"
  }.freeze

  # Preserve paths, hostnames and product spelling in the diagram.
  def map_label(text)
    text.gsub(/[^\s]+/) do |word|
      case word
      when "vm" then "VM"
      when "k3s", "node_exporter", "cert-manager", "master", "postgres", "4xx" then word
      when /[\/.]/, /\Aworker\d+\z/ then word
      else word.gsub(/(?:\A|-)[a-z]/, &:upcase)
      end
    end
  end

  def glyph(key)
    tag.svg(tag.path(d: ICONS.fetch(key)), viewBox: "0 0 24 24", class: "glyph", aria: { hidden: true })
  end

  def incident_icon(alert)
    return :dns if alert.name == "DnsFailover"
    case Responses.for(alert)&.key
    when "heartbeat_lost", "vm_update_failed" then :vm
    when "key_rotation" then :key
    when "certificate_not_renewed" then :cert
    when "drive_missing", "disk_failing", "space_low", "volume_full" then :disk
    when "vpn_leak", "suspicious_activity" then :vpn
    when "failed_logins" then :lock
    when "backup_failed", "restore_test_failed" then :cloud
    when "kubernetes_down", "service_down" then :cluster
    when "patching_failed", "setup_incomplete" then :deploy
    when "logs_trouble", "files_damaged" then :files
    when "handrail_trouble" then :database
    else :server
    end
  end

  def incident_subject(alert)
    (alert.machine || alert.labels.values_at("page", "namespace", "backup", "what", "service", "name").compact.first || alert.name).to_s
  end

  def history_link(row)
    return [row.url, "View on GitHub"] if row.url
    return ["#{Settings[:repositoryUrl]}/commits/main/", "Browse commits"] if row.kind == :commit
    file = case row.source
           when "Helm / Flux" then "cluster/flux/releases/releases.yaml"
           when "Ansible" then "vm/ansible/playbooks/site.yaml"
           when "Argo Workflows" then "cluster/helm/patching/templates/cronworkflow.yaml" if row.kind == :patch
           when "GitHub Actions" then ".github/workflows/image-updates.yml"
           when "Secret sync" then "cluster/helm/cluster-secrets/values.yaml"
           when "cert-manager", "TLS certificate" then "cluster/helm/networking/templates/tls.yaml"
           when /Prometheus/
             if row.kind == :patch
               row.title.match?(/vm/i) ? "vm/ansible/roles/patching/files/homecloud-patch.sh" : "cluster/ansible/roles/patch/files/homecloud-patch.sh"
             else
               "vm/ansible/roles/updates/templates/homecloud-update.sh.j2"
             end
           end
    [Settings.github(file), "View configuration"] if file
  end

  def incident_tabs
    { "open" => "Open", "quiet" => "Snoozed", "closed" => "Resolved" }
  end
end
