# Stores a new key in Vaultwarden, through a small service beside the Bitwarden CLI. It takes new values
# for a list of items and never tells one, see "Changing a Secret" in the README of cluster-secrets
module Vault
  module_function

  def items = Settings[:keys][:items].transform_keys(&:to_s)
  def choices(kind) = items.select { |_, item| item[:kind] == kind }.map { |name, item| [item[:title], name] }

  def writer_url = ENV.fetch("HANDRAIL_VAULT_WRITER_URL", Settings[:keys][:url]).to_s.delete_suffix("/")

  def writer_configured?
    uri = URI.parse(writer_url)
    uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && !uri.query && !uri.fragment
  rescue URI::InvalidURIError
    false
  end

  def store(item, password:, username: nil)
    raise Unavailable.new("Secure vault writer unavailable", failed_at: "handrail", reason: "not set up") unless writer_configured? && items.key?(item)
    HttpJson.post("#{writer_url}/items/#{ERB::Util.url_encode(item)}", { username:, password: }.compact, name: "Vaultwarden writer", timeout: 60, secret_answer: true, ca_file: ENV["HANDRAIL_VAULT_CA_FILE"])
  end
end
