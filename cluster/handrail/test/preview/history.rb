module SampleHistory
  def self.build(now)
    rows = [
      [12, :deploy, "dns / pi-hole", "Helm / Flux", :failed, "Helm revision 42 · chart 2.29.1\nReady = False · UpgradeFailed\n0 of 1 pods ready after 5m\nFailedScheduling · worker2 not ready"],
      [17, :commit, "Update Pi-hole scheduling rules", "GitHub", :committed, "Prefer worker2 for DNS and keep worker1 available for failover."],
      [24, :ansible, "VM services", "Ansible", :success, "vm/ansible/playbooks/site.yaml\nok = 37 · changed = 2\nunreachable = 0 · failed = 0"],
      [58, :job, "vpn / protonvpn", "Secret sync", :success, "ExternalSecret · vpn/protonvpn\nReady = True · SecretSynced"],
      [124, :patch, "Monthly patching", "Argo Workflows", :success, "patching-12309 · Succeeded\nmaster, worker1, worker2, worker3 ready\nVPN checks passed"],
      [615, :patch, "VM security updates", "Prometheus", :failed, "homecloud_patch_success = 0\nHost = vm · Previous patch interrupted"],
      [1320, :job, "TLS certificate renewal", "cert-manager", :success, "monitoring / grafana · Ready = True\nReason = Issued"],
      [2510, :job, "Image updates", "GitHub Actions", :success, "Run #284 · schedule\nStatus = completed\nConclusion = success"]
    ].map { |age, kind, title, source, state, body| ChangeHistory::Event.new(now - age.minutes, kind, title, source, state, body, title, nil) }
    ChangeHistory.new(rows)
  end
end
