# Only for the family page. Everything else reaches the phone through Alertmanager. Somebody waits for
# an answer, so it looks like a P2, see "How They Are Written" in cluster/helm/ntfy/README.md
module Ntfy
  module_function

  def send_message(title, message)
    HttpJson.post(Settings.url(:ntfy), { topic: Settings[:family][:topic], title: "🟠 P2 #{title.upcase_first}", message:, priority: 4 }, name: "ntfy", token: ENV["NTFY_TOKEN"])
  end
end
