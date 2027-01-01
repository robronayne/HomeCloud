# Only for the family page. Everything else reaches the phone through Alertmanager
module Ntfy
  module_function

  def send_message(title, message)
    HttpJson.post(Settings.url(:ntfy), { topic: Settings[:family][:topic], title:, message:, priority: 4 }, name: "ntfy", token: ENV["NTFY_TOKEN"])
  end
end
