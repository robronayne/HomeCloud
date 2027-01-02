require_relative "../test_helper"

# Without a database, as on a day when the postgres Pi is what broke
class PagesTest < ActionDispatch::IntegrationTest
  PASSWORD = ENV.fetch("HANDRAIL_PASSWORD")

  def sign_in = post("/login", params: { password: PASSWORD })

  test "everything needs a login" do
    { get: %w[/ /runs /settings /alerts/aa /commands/x], post: %w[/alerts/aa/commands /settings] }.each do |verb, paths|
      paths.each do |path|
        public_send(verb, path)
        assert_redirected_to "/login", "#{verb} #{path}"
      end
    end
  end

  test "the priority of Falco is not the one of an alert" do
    priorities = [{ severity: "warning", priority: "4" }, { severity: "critical", priority: "2" }, { severity: "warning", priority: "P2" }].map do |labels|
      Alert.from_alertmanager(raw_alert("SuspiciousActivity", labels).deep_stringify_keys).priority
    end
    assert_equal %w[P3 P1 P2], priorities
  end

  test "a headline names the mount only when the alert does, and keeps a title that starts with its subject" do
    headline = ->(name, labels, title) { Alert.from_alertmanager(raw_alert(name, labels, title:).deep_stringify_keys).headline }
    assert_equal "Missing mount /mnt/ssd on master", headline.("DiskMissing", { node: "master", mount: "/mnt/ssd" }, "master: /mnt/ssd is missing")
    assert_equal "A title", headline.("DiskMissing", { node: "master" }, "A title")
    assert_equal "worker2: damaged files", headline.("FilesDamaged", { node: "worker2" }, "worker2: damaged files")
    assert_equal "Alert for emby is slow", headline.("Other", {}, "emby is slow")
  end

  test "a wrong password gets 401, which the FailedLogins alert counts" do
    post "/login", params: { password: "wrong" }
    assert_response :unauthorized
    get "/"
    assert_redirected_to "/login"
  end

  test "no password at all lets nobody in" do
    replace(Login, :password) { "" }
    post "/login", params: { password: "" }
    assert_response :service_unavailable
  end

  test "another password ends every login" do
    sign_in
    get "/settings"
    assert_response :success
    replace(Login, :password) { "a-new-password-for-tests" }
    get "/settings"
    assert_redirected_to "/login"
  end

  test "it goes back to the alert after the login, and to no other site" do
    get "/alerts/abc123"
    sign_in
    assert_redirected_to "/alerts/abc123"
  end

  test "the inbox links to ranked diagnostics without executing an action" do
    alerts_are([raw_alert("DiskMissing", { node: "master", mount: "/mnt/ssd", severity: "critical" }, title: "The SSD is missing")])
    results = { mounted: Checks::Result.new(state: :bad, label: "Mount"), drive: Checks::Result.new(state: :info, label: "Drive", text: "unmounted") }
    diagnosis = Object.new
    diagnosis.define_singleton_method(:refresh) { self }
    diagnosis.define_singleton_method(:results) { results }
    replace(Diagnosis, :for) { |_| diagnosis }
    sign_in
    get "/"
    assert_select "h2", "The SSD is missing"
    assert_select ".incident[href='/alerts/abc123'] h2", "The SSD is missing"
    assert_select ".inbox .topology", 0
    assert_select ".inbox form.snooze-form", 1
    assert_select ".notice", /cannot save incident history/
    get "/alerts/abc123"
    assert_response :success
    assert_select ".topology .vertex.bad", /Missing/
    assert_select "button", text: "Open the runbook", count: 0
    assert_select "form.snooze-form", 0
    assert_select ".probes > div:first-child#probe-mounted input[value=mount_ssd]"
    assert_select ".remedy", 1
    occurrence = css_select("input[name=occurrence]").first["value"]
    results[:drive] = Checks::Result.new(state: :info, label: "Drive", text: "mounted")
    assert_empty Commands.recent
    results[:mounted] = Checks::Result.new(state: :ok, label: "Mount")
    get "/alerts/abc123", headers: { "X-Poll" => "1" }
    assert_select ".vertex.ok", /Mounted/
    assert_select ".remedy", 0
    post "/alerts/abc123/commands", params: { occurrence:, check: "mounted", key: "mount_ssd" }
    assert_response :unprocessable_content
    assert_empty Commands.recent
    get "/alerts/abc123", headers: { "X-Poll" => "1" }
    assert_select "header", 0
  end

  test "heartbeat endpoints share the tailnet and keep individual states and diagnostic links" do
    sign_in
    results = { sender: :info, tailnet: :bad, on: :ok, receiver: :info, last: :bad }.transform_values do |state|
      Checks::Result.new(state:, label: "Heartbeat")
    end
    diagnose("HeartbeatNotReceived", results)
    get "/alerts/abc123"
    assert_response :success
    assert_select ".map-area[aria-label='Tailscale Network'] > .map-link" do
      assert_select ".map-area[aria-label='Kubernetes'] a.bad[href='#probe-tailnet'] svg"
      assert_select ".map-area + .wire + .map-area[aria-label='Windows PC']" do
        assert_select ".map-area[aria-label='WSL 2 VM']" do
          assert_select "a.ok[href='#probe-on'] svg"
          assert_select "a.info[href='#probe-receiver']"
          assert_select "a.bad[href='#probe-last']", /Overdue/
        end
      end
    end
    results[:tailnet] = results[:tailnet].with(state: :ok)
    get "/alerts/abc123", headers: { "X-Poll" => "1" }
    assert_select ".topology a.ok[href='#probe-tailnet']"
    assert_select ".topology a.bad", 1
  end

  test "connection labels sit between the endpoints" do
    sign_in
    diagnose("FailedLogins", { device: Checks::Result.new(state: :info, label: "Client") }, ip: "192.168.1.20", page: "grafana")
    get "/alerts/abc123"
    assert_select ".map-bridge > .map-area + .map-caption", "Sign-In Attempts"
    assert_select ".map-caption + .map-area[aria-label='Access Log']"
    kubernetes_has("/apis/external-secrets.io/v1/externalsecrets", { items: [] })
    results = { database: Checks::Result.new(state: :bad, label: "Connection") }
    diagnose("HandrailNoDatabase", results)
    get "/alerts/abc123"
    assert_select ".map-bridge > .map-area + .map-caption.bad", "Database Connection"
    assert_select ".map-caption + .map-area[aria-label='Database Host']"
    results[:database] = results[:database].with(state: :ok)
    get "/alerts/abc123", headers: { "X-Poll" => "1" }
    assert_select ".map-caption.ok", "Database Connection"
  end

  test "Now says so when Alertmanager is away" do
    stub_request(:get, /alerts/).to_timeout
    sign_in
    get "/"
    assert_response :success
    assert_select "h2", /Alertmanager does not answer/
  end

  test "only incidents history and settings are navigable" do
    sign_in
    get "/"
    assert_equal %w[Incidents History Settings], css_select("nav a").map { |a| a.text.strip }
    %w[/runbooks /runbooks/disk-health /coverage /buttons /checks /runs/1 /night].each do |page|
      get page
      assert_response :not_found
    end
    post "/commands", params: { key: "deploy_now" }
    assert_response :not_found
    post "/runs"
    assert_response :not_found
  end

  test "defaults to dark and keeps customized inbox options on this browser" do
    sign_in
    alerts_are([raw_alert("DiskMissing", node: "master")])
    get "/"
    assert_select "html.dark"
    assert_select ".snooze-open", 1
    assert_select "select[name=minutes] option[selected][value='60']"
    post "/settings", params: { minutes: "30", order: "oldest", trend: "0", log: "0" }
    get "/"
    assert_select "select[name=minutes] option[selected][value='30']"
    get "/settings"
    assert_select "input[name=brand]", 0
    assert_select "input#trend[checked]", 0
    assert_select "input#log[checked]", 0
    assert_select "select[name=order] option[selected][value=oldest]"
  end

  test "display settings persist on this device" do
    sign_in
    post "/settings", params: { theme: "dark", zone: "UTC", compact: "1" }
    assert_redirected_to "/settings"
    follow_redirect!
    assert_select "html.dark body.compact"
    post "/settings", params: { theme: "anything", zone: "UTC" }
    assert_response :unprocessable_content
  end

  def diagnose(name, results, **labels)
    raw = raw_alert(name, labels)
    alerts_are([raw])
    diagnosis = Object.new
    diagnosis.define_singleton_method(:refresh) { self }
    diagnosis.define_singleton_method(:results) { results }
    replace(Diagnosis, :for) { |_| diagnosis }
    Time.iso8601(raw[:startsAt]).iso8601(6)
  end

  test "a button runs, and the page asks how far it is" do
    shell_answers { "restarted\n" }
    sign_in
    occurrence = diagnose("HeartbeatNotReceived", { on: Checks::Result.new(state: :ok, label: "VM"),
      tailnet: Checks::Result.new(state: :bad, label: "Connector") })
    post "/alerts/abc123/commands", params: { occurrence:, check: "tailnet", key: "restart_service", with: { service: "vpn/gluetun" } }
    assert_response :unprocessable_content
    post "/alerts/abc123/commands", params: { occurrence:, check: "tailnet", key: "restart_service", with: { service: "networking/networking-tailscale" } }
    assert_response :success
    path = css_select("#tray .command [data-poll]").first["data-poll"]
    50.times { Commands.running.any? ? sleep(0.02) : break }
    get path, headers: { "X-Poll" => "1" }
    assert_select "[data-final] li.done", 2
    assert_select "header", 0
    assert_match(/kubectl rollout restart deployment\/networking-tailscale -n networking/, response.body)
  end

  test "a disruptive action runs on one submit and still checks the target and occurrence" do
    ran = shell_answers
    sign_in
    occurrence = diagnose("VpnLeak", { leak: Checks::Result.new(state: :bad, label: "Test"),
      running: Checks::Result.new(state: :info, label: "Stoppable", text: "1 would stop") }, namespace: "apps")
    values = { occurrence:, check: "leak", key: "stop_namespace", with: { namespace: "apps" } }
    get "/alerts/abc123"
    assert_select ".remedy button[type=submit]", "Stop deployments in apps"
    assert_select "[data-hold], input[name=held]", 0
    post "/alerts/abc123/commands", params: values.merge(with: { namespace: "argo" })
    assert_response :unprocessable_content
    post "/alerts/abc123/commands", params: values.merge(key: "eval")
    assert_response :unprocessable_content
    kubernetes_has("/apis/apps/v1/namespaces/apps/deployments", { items: [] })
    post "/alerts/abc123/commands", params: values
    assert_response :success
    assert_select "#tray .command"
    50.times { Commands.running.any? ? sleep(0.02) : break }
    no_alerts
    post "/alerts/abc123/commands", params: values
    assert_response :unprocessable_content
    assert_empty ran
  end

  test "another site cannot press a button" do
    ran = shell_answers
    sign_in
    ActionController::Base.allow_forgery_protection = true
    post "/alerts/abc123/commands", params: { key: "deploy_now" }, headers: { "Origin" => "https://evil.example" }
    assert_response :unprocessable_content
    assert_empty ran
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  test "the bar with the title, the time and the X is above what scrolls" do
    shell_answers { "ok" }
    sign_in
    occurrence = diagnose("HeartbeatNotReceived", { on: Checks::Result.new(state: :ok, label: "VM"), tailnet: Checks::Result.new(state: :bad, label: "Connector") })
    post "/alerts/abc123/commands", params: { occurrence:, check: "tailnet", key: "restart_service", with: { service: "networking/networking-tailscale" } }
    assert_select ".command > [data-poll]:first-child > .state > .line:first-child" do
      assert_select "b", "Restart networking/networking-tailscale"
      assert_select "button[data-close]", 1
    end
    50.times { Commands.running.any? ? sleep(0.02) : break }
  end

  test "a graph of more than a day shows the time too, and its number is always the last one" do
    now = Time.current.to_i
    line = Checks::Graph::Line.new(name: nil, points: [[now - 72.hours.to_i, 1.0], [now, 48.0]], unit: "°C", digits: 0, step: 300, from: now - 72.hours.to_i, to: now, mark: nil)
    html = Nokogiri::HTML5.fragment(ApplicationController.helpers.graph(line))
    assert_equal "48°C", html.at("figcaption b").text
    assert_equal "", html.at("output").text
    assert_match(/\A[A-Z][a-z]{2} \d+ \d\d:\d\d\z/, html.at("small span").text)
  end

  test "no page has a script or a style of its own" do
    stub_request(:get, /#{url(:kubernetes)}/).to_timeout
    sign_in
    get "/settings"
    assert_response :success
    assert_match(/default-src 'none'/, response.headers["Content-Security-Policy"])
    assert_select "[style], [onclick]", 0
  end

  test "Kubernetes and Prometheus can ask without a login" do
    get "/up"
    assert_response :success
    get "/metrics"
    assert_match(/^handrail_database_up 0$/, response.body)
  end

  test "only Alertmanager can send alerts" do
    post "/hooks/alertmanager", params: "{}"
    assert_response :unauthorized
    post "/hooks/alertmanager", params: "{}", headers: { "Authorization" => "Bearer wrong" }
    assert_response :unauthorized
    # So that it sends them again later
    post "/hooks/alertmanager", params: { alerts: [raw_alert("X")] }.to_json, headers: { "Authorization" => "Bearer #{ENV.fetch('HANDRAIL_WEBHOOK_TOKEN')}" }
    assert_response :service_unavailable
  end

  test "the family page is off, and cannot run a command when enabled" do
    get "/family"
    assert_response :not_found
    ran = shell_answers { "running" }
    prometheus_says([{ monitor_name: "Films" }, 0])
    all = Settings.all.merge(family: { enabled: true, owner: "Sam", topic: "x", services: [{ name: "Films", container: "emby" }] })
    replace(Settings, :all) { all }
    get "/family"
    assert_select "p", "It is not answering."
    post "/family", params: { service: "Portainer", do: "restart" }
    assert_empty ran
    2.times { post "/family", params: { service: "Films", do: "restart" } }
    50.times { Commands.running.any? ? sleep(0.02) : break }
    assert_response :unprocessable_content
    assert_empty ran
  end

  test "a cordoned node has a targeted action and readable passing evidence" do
    sign_in
    kubernetes_has("/api/v1/nodes/worker1", object("worker1", ready: true, spec: { unschedulable: true }))
    shell_answers { "NAME    STATUS\nworker1 Ready,SchedulingDisabled\n" }
    checks = Responses.for(alert("PiOutOfService", node: "worker1")).checks
    diagnose("PiOutOfService", checks.slice(:open, :ready, :nodes).transform_values(&:result), node: "worker1")
    get "/alerts/abc123"
    assert_select "h1", "Node worker1 is cordoned"
    assert_select "#probe-open button[type=submit]", "Uncordon worker1"
    assert_select "#probe-ready .ok span", /Ready=True/
    assert_select "#probe-nodes pre", /\A\$ kubectl get nodes -o wide\nNAME/
  end
end
