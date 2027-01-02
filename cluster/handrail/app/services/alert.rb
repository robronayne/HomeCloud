# An alert, from Alertmanager while it lasts and from the database after that
Alert = Data.define(:fingerprint, :name, :labels, :title, :message, :starts_at, :ends_at, :silenced) do
  def self.from_alertmanager(alert)
    new(fingerprint: alert["fingerprint"], labels: alert["labels"], name: alert.dig("labels", "alertname"),
        title: alert.dig("annotations", "title") || alert.dig("labels", "alertname"),
        message: alert.dig("annotations", "message"), starts_at: Time.zone.parse(alert["startsAt"]), ends_at: nil,
        silenced: alert.dig("status", "silencedBy").present? || (alert.dig("status", "silencedBy").nil? && alert.dig("status", "state") == "suppressed"))
  end

  def critical? = labels["severity"] == "critical"
  # P1 to P3, or what kind of planned work it is. See "How They Are Written" in cluster/helm/ntfy/README.md
  # Falco has a label with this name too, which is a number
  def priority = labels["priority"].to_s[/\AP\d\z/] || (critical? ? "P1" : "P3")
  def over? = ends_at.present?
  # Which Pi it is about, if it is about one
  def machine = [labels["node"], labels["instance"].to_s.split(":").first].find { |name| Settings.machines.key?(name) }
  # Keep hostnames and resource names intact, including on older alerts whose
  # notification text predates the incident view.
  def headline
    host = labels["node"].presence || machine || "unknown host"

    case name
    when "PiOutOfService" then "Node #{host} is cordoned"
    when "PiDown" then "Metrics unavailable on #{host}"
    when "KubernetesDown" then "Node #{host} is not Ready"
    when "PiHot" then "High temperature on #{host}"
    when "HeartbeatNotReceived" then "Cluster heartbeat overdue"
    when "DiskReadOnly" then "Read-only filesystem on #{host}"
    when "DiskTestFailed" then "Disk write test failed on #{host}"
    when "DiskErrors" then "Disk errors on #{host}"
    when "DiskUnhealthy" then "SMART failure on #{host}"
    when "DiskNotChecked" then "Disk check overdue on #{host}"
    when "PatchLate" then "Patching overdue on #{labels['node']}"
    when "SecurityServiceDown" then "Missing replicas for #{labels['what']}"
    when "HomeServiceIncomplete" then "Incomplete configuration for #{labels['name']}"
    when "VolumeStopped" then "Volume limit reached for #{labels['claim']}"
    when "VolumeNotMeasured" then "Volume usage unknown for #{labels['claim']}"
    when "LogFlood" then "High log ingestion rate"
    when "VpnLeak" then "VPN egress failure in #{labels['namespace']}"
    when "VpnNotTested" then "VPN test overdue in #{labels['namespace']}"
    else
      return "Missing mount #{labels['mount']} on #{host}" if name == "DiskMissing" && labels["mount"].present? && title.include?(labels["mount"])
      return "Alert for #{title}" if title.match?(/\A[a-z]/) && title.exclude?(": ")

      title
    end
  end

  def summary
    case name
    when "PiOutOfService" then "The node has been cordoned for at least an hour. Existing pods keep running."
    when "PiDown" then "Prometheus has failed to scrape node_exporter for at least three minutes."
    when "KubernetesDown" then "Kubernetes has not reported the node as Ready for at least five minutes."
    when "HeartbeatNotReceived" then "The VM has not received a heartbeat from Alertmanager in the last 30 minutes."
    when "DiskReadOnly" then "The filesystem at #{labels['mountpoint']} is mounted read-only."
    when "DiskMissing" then "The expected filesystem is missing at #{labels['mount']}."
    when "DiskTestFailed" then "The write or read-back test failed on #{labels['mount']}."
    when "HandrailNoDatabase" then "Handrail cannot save incident history or command records."
    when "VpnLeak" then "The operator reported a VPN bypass or an inactive lockdown policy."
    when "SecurityServiceDown" then "The ready or available replica count has been below the desired count for 20 minutes."
    when "VolumeNotMeasured" then "The operator cannot enforce the volume budget without a size measurement."
    when "FailedLogins" then "Repeated sign-in failures from #{labels['ip']} within ten minutes."
    when "DiskAlmostFull" then "Filesystem #{message.to_s.squish}"
    when "PatchFailed" then "The patch run failed on #{labels['node']}. Check the patch log for the failed step."
    when "PatchingStopped" then "The Argo patch workflow recorded a failure."
    when "HomeServiceIncomplete" then "The operator could not create the #{labels['part']} resource."
    when "OperatorDown" then "Prometheus has no successful scrape of the HomeCloud operator in the last 15 minutes."
    when "VMUpdateFailed" then "The nightly deployment reported a failure. Check the VM update journal."
    when "DiskNotChecked" then "The scheduled #{labels['check']} check is overdue."
    when "LogFlood" then "Loki received #{message.to_s.split('. ').first}."
    when "VolumeStopped" then "The operator stopped the workload after its volume exceeded the hard limit."
    else message.to_s.gsub(/(Steps: )?https?:\S+/, "").squish
    end
  end
end
