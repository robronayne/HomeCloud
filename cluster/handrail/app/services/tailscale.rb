# The devices and people on the tailnet. The login is an OAuth client that can do these things only, see
# "Tailscale" in cluster/handrail/README.md
module Tailscale
  module_function

  def ready? = ENV["TAILSCALE_CLIENT_ID"].present? && ENV["TAILSCALE_CLIENT_SECRET"].present?

  def devices = ask(:get, "tailnet/-/devices")["devices"]
  def users = ask(:get, "tailnet/-/users")["users"]
  def device(address) = devices.find { |device| Array(device["addresses"]).include?(address) }
  def owner_of(device) = users.find { |user| user["loginName"] == device["user"] }

  # It has to sign in again
  def expire(device) = ask(:post, "device/#{device['nodeId']}/expire")
  def remove(device) = ask(:delete, "device/#{device['nodeId']}")
  def suspend(user) = ask(:post, "users/#{user['id']}/suspend")
  def restore(id) = ask(:post, "users/#{ERB::Util.url_encode(id)}/restore")

  # For one machine to join with, within a day
  def new_key
    ask(:post, "tailnet/-/keys", { description: "Made by Handrail", expirySeconds: 86_400,
                                   capabilities: { devices: { create: { reusable: false, ephemeral: false, preauthorized: true, tags: [Settings[:tailscale][:tag]] } } } })["key"]
  end

  def ask(method, path, body = {})
    raise Unavailable, "Handrail has no login for Tailscale yet. Add the item handrail-tailscale to Vaultwarden, see its README" unless ready?

    url = "#{Settings[:tailscale][:url]}/api/v2/#{path}"
    options = { name: "Tailscale", token:, proxy: Settings.url(:proxy), timeout: 12 }
    case method
    when :get then HttpJson.get(url, **options)
    when :post then HttpJson.post(url, body, **options)
    when :delete then HttpJson.delete(url, **options)
    end
  end

  # Good for an hour
  def token
    Rails.cache.fetch("tailscale/token", expires_in: 50.minutes) do
      HttpJson.form("#{Settings[:tailscale][:url]}/api/v2/oauth/token", { client_id: ENV["TAILSCALE_CLIENT_ID"], client_secret: ENV["TAILSCALE_CLIENT_SECRET"] },
                    name: "Tailscale", proxy: Settings.url(:proxy), timeout: 12, secret_answer: true).fetch("access_token")
    end
  end
end
