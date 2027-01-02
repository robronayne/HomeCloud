class ChangeSources
  # A release that waits this long for another one is stuck
  WAITS = 1.hour
  # Include work that changes hosts or deployed configuration. Exclude content
  # scrapers, lint, builds, and other scheduled data collection.
  INFRASTRUCTURE = /patch|upgrade|deploy|rollout|maintenance|cleanup|prune|restart|rotat|renew|reconcil|migrat|failover|image.update|update.*image/i
  def self.infrastructure?(name)
    name.to_s.match?(INFRASTRUCTURE) && !name.to_s.match?(/scrap|lint|build|test/i)
  end

  def commits
    github("commits", sha: "main", per_page: 1).first(1).map do |row|
      title, body = row.dig("commit", "message").to_s.split("\n", 2)
      event(row.dig("commit", "committer", "date"), :commit, title.to_s.strip, "GitHub", :committed, body.to_s.strip, :commit, url: row["html_url"])
    end
  end

  def pipelines
    github("actions/runs", branch: "main").fetch("workflow_runs").map do |row|
      next unless self.class.infrastructure?(row["name"])
      finished = row["status"] == "completed"
      event(finished ? row["updated_at"] : row["created_at"], :automation, row["name"],
            "GitHub Actions", outcome(row["conclusion"] || row["status"]),
            "Run ##{row['run_number']} · #{row['event']}\nStatus = #{row['status']}\nConclusion = #{row['conclusion'] || 'pending'}", [:pipeline, row["name"]], url: row["html_url"])
    end
  end

  def releases
    Kubernetes.list(:helmrelease).filter_map do |release|
      name = resource(release)
      rows = Array(release.dig("status", "history")).map do |attempt|
        version = [attempt["chartVersion"], attempt["appVersion"]].compact.uniq.join(" / ")
        event(attempt["lastDeployed"], :deploy, name, "Helm / Flux", outcome(attempt["status"]),
              "Chart #{version} · revision #{attempt['version']}\nHelm status = #{attempt['status'] || 'unknown'}", :deploy)
      end
      ready = Kubernetes.condition(release, "Ready")
      if ready && ready["status"] != "True"
        rows << event(ready["lastTransitionTime"], :deploy, name, "Helm / Flux",
                      readiness(ready), "Flux Ready = #{ready['status']}\nReason = #{ready['reason']}", :deploy)
      end
      latest = rows.compact.max_by(&:at)
      latest&.with(group: together(:deploy, name, latest.state))
    end
  end

  def workflows
    Kubernetes.list(:workflow, namespace: "argo").map do |row|
      name = row.dig("metadata", "name")
      status = row["status"] || {}
      cron = row.dig("metadata", "labels", "workflows.argoproj.io/cron-workflow") || owner(row, "CronWorkflow")
      cron ||= "patching" if name.start_with?("patching-")
      next unless self.class.infrastructure?(cron)
      failed = (status["nodes"] || {}).values.select { |node| %w[Error Failed].include?(node["phase"]) }
      evidence = ["#{name} · #{status['phase']}", "Progress = #{status['progress'] || 'unknown'}",
                  *failed.first(6).map { |node| "#{node['displayName']} = #{node['phase']}" }].join("\n")
      event(status["finishedAt"] || status["startedAt"] || row.dig("metadata", "creationTimestamp"),
            cron == "patching" ? :patch : :job, cron, "Argo Workflows", outcome(status["phase"]), evidence, [:argo, cron])
    end
  end

  def jobs
    Kubernetes.list(:job).map do |row|
      status = row["status"] || {}
      terminal = Array(status["conditions"]).find { |c| c["status"] == "True" && %w[Complete Failed].include?(c["type"]) }
      state = terminal ? outcome(terminal["type"]) : (status["active"].to_i.positive? ? :running : :unknown)
      cron = owner(row, "CronJob")
      next unless self.class.infrastructure?(cron)
      title = [row.dig("metadata", "namespace"), cron].compact.join("/")
      evidence = "#{resource(row)}\nCondition = #{terminal&.dig('type') || state}\nSucceeded = #{status['succeeded'].to_i} · Failed = #{status['failed'].to_i}"
      event(terminal&.dig("lastTransitionTime") || status["completionTime"] || status["startTime"] || row.dig("metadata", "creationTimestamp"),
            :job, title, "Kubernetes CronJob", state, evidence, [:cron, title])
    end
  end

  # Render only the allowlisted recap counters. Raw playbook logs can contain secrets.
  def ansible
    lines = Loki.lines('{node="vm",service="homecloud-update"} |~ "unreachable=.*failed="', since: ChangeHistory::WINDOW.ago, limit: 10)
    lines.filter_map do |line|
      counts = line.text.scan(/\b(ok|changed|unreachable|failed|skipped|rescued|ignored)=(\d+)\b/).to_h
      next unless counts.key?("failed") && counts.key?("unreachable")
      failed = counts["failed"].to_i + counts["unreachable"].to_i
      event(line.time, :ansible, "VM services", "Ansible", failed.zero? ? :success : :failed,
            "vm/ansible/playbooks/site.yaml\n#{counts.map { |k, v| "#{k} = #{v}" }.join(' · ')}", :ansible_vm)
    end
  end

  def certificates = reconciliations(:certificate, "TLS certificate", "notBefore")
  def secrets = reconciliations(:externalsecret, "Secret sync", "refreshTime")

  # Use the run timestamp as event time. The scrape time only pairs a result
  # with the run it describes. Last-success gauges only ever describe success.
  def maintenance
    query = '{__name__=~"homecloud_(patch|update)_(last_run_timestamp_seconds|last_success_timestamp_seconds|success)|node_textfile_mtime_seconds"}'
    _, series = Prometheus.range(query, from: ChangeHistory::WINDOW.ago)
    outcomes = {}
    series.each do |row|
      next unless row.labels["__name__"] =~ /\Ahomecloud_(.+)_success\z/
      task = Regexp.last_match(1)
      row.value.each { |time, value| outcomes[[task, identity(row), time]] = { 1.0 => :success, 0.0 => :failed }.fetch(value.to_f, :unknown) }
    end
    events = {}
    paired = {}
    series.each do |row|
      metric = row.labels["__name__"]
      task = case metric
             when "node_textfile_mtime_seconds" then row.labels["file"].to_s[%r{(?:^|/)(patch|update)\.prom$}, 1]
             else metric.to_s[/\Ahomecloud_(.+)_last_(?:run|success)_timestamp_seconds\z/, 1]
             end
      next unless task
      host = identity(row)
      row.value.each do |time, value|
        next unless value.finite? && value.positive? && value <= time + 60
        state = if metric.include?("last_success")
          :success
        else
          outcomes.fetch([task, host, time], :unknown)
        end
        title = { "patch" => "OS patch", "update" => "VM update" }.fetch(task)
        key = [task, host, value.to_i]
        next if events[key] && state == :unknown
        paired[[task, host, time]] = true unless metric.include?("last_success")
        evidence = "#{metric} = #{value.to_i}"
        evidence += "\nhomecloud_#{task}_success = #{ { success: 1, failed: 0 }.fetch(state, 'unavailable') }" unless metric.include?("last_success")
        events[key] = event(Time.zone.at(value), task == "patch" ? :patch : :job, "#{title} · #{host}", "Prometheus", state, evidence, [task, host])
      end
    end
    # An older success must not mask a newer failure when the run clock
    # isn't exported. Explicitly label that timestamp as an observation.
    outcomes.group_by { |(task, host, _), _| [task, host] }.each do |group, samples|
      (task, host, time), state = samples.max_by { |(_, _, sample), _| sample }
      next unless state == :failed && !paired[[task, host, time]]
      events[group] = event(Time.zone.at(time), task == "patch" ? :patch : :job, "#{task.humanize} · #{host}",
                            "Prometheus observation", state, "homecloud_#{task}_success = 0\nRun time unavailable. Time shown is the latest observation.", group)
    end
    events.values
  end

  private

  def github(path, **params)
    repo = URI(Settings[:repositoryUrl]).path.delete_suffix(".git")
    HttpJson.get("https://api.github.com/repos#{repo}/#{path}", params: { per_page: 100 }.merge(params),
                 name: "GitHub", proxy: Settings.url(:proxy), timeout: 5)
  end

  def identity(row) = row.labels["instance"].to_s.split(":").first || row.labels["job"]
  def owner(row, kind)
    Array(row.dig("metadata", "ownerReferences")).find { |ref| ref["kind"] == kind }&.dig("name")
  end

  def resource(row) = row.fetch("metadata").values_at("namespace", "name").compact.join("/")

  # After each commit, Flux upgrades a release once those that it depends on are ready. Neither is a failure
  def readiness(ready)
    return ready["reason"].to_s.start_with?("Progressing") ? :running : :unknown if ready["status"] != "False"

    waiting = ready["reason"] == "DependencyNotReady" && Time.iso8601(ready["lastTransitionTime"]) > WAITS.ago
    waiting ? :running : :failed
  end

  def reconciliations(kind, label, field)
    Kubernetes.list(kind).map do |row|
      ready = Kubernetes.condition(row, "Ready")
      failed = ready && ready["status"] == "False"
      at = failed ? ready["lastTransitionTime"] : row.dig("status", field)
      event(at, :job, resource(row), label, failed ? :failed : (ready&.dig("status") == "True" ? :success : :unknown),
            "#{resource(row)}\nReady = #{ready&.dig('status') || 'unknown'} · #{ready&.dig('reason')}\n#{failed ? 'lastTransitionTime' : field} = #{at}", together(kind, resource(row), failed ? :failed : :success))
    end
  end

  # What worked needs one row for all of its kind. What failed keeps its own, or the next success of
  # something else would hide it
  def together(kind, name, state) = %i[success running].include?(state) ? kind : [kind, name]

  def event(at, kind, title, source, state, evidence, group, url: nil)
    return if at.blank?
    url = nil unless url.to_s.start_with?("#{Settings[:repositoryUrl]}/")
    ChangeHistory::Event.new(at.is_a?(String) ? Time.iso8601(at) : at, kind, title, source, state, evidence, group, url)
  end

  def outcome(value)
    case value.to_s.downcase
    when "success", "complete", "succeeded", "deployed", "superseded" then :success
    when "failure", "failed", "error", "timed_out" then :failed
    when "pending", "in_progress", "queued", "running", /^pending-/ then :running
    when "cancelled", "skipped" then :skipped
    else :unknown
    end
  end
end
