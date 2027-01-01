# Instructions come from trusted application configuration, never alert links.
class RotationGuide
  VAULT = "https://vaultwarden.homecloud.internal/#/vault"
  PROTON = "https://account.proton.me/u/0/vpn/WireGuard"
  ACTIONS = %w[replace_vpn_key replace_aws_key replace_photos_key new_password new_tailscale_key].freeze
  attr_reader :key, :item, :links

  def self.for(option, response)
    return unless option && ACTIONS.include?(option.action.key)
    new(option.action.key, option.params[:item], response.respond_to?(:links) ? response.links : {})
  end

  def initialize(key, item, links = {})
    @key, @item, @links = key, item, links
  end

  def automatic?(request)
    request.ssl? && (key == "replace_photos_key" || Vault.writer_configured?)
  end

  def instructions
    case key
    when "replace_vpn_key"
      "Open Proton VPN and create a WireGuard configuration for GNU/Linux. Copy only the PrivateKey value. Keep the previous key until the new tunnel passes its connection check."
    when "replace_aws_key", "replace_photos_key"
      "Open the affected IAM user’s Security credentials. Create an access key for the backup job and save the ID and secret together. Verify a backup before retiring the previous key."
    when "new_tailscale_key"
      "Create a single-use auth key with the device’s approved tag. Confirm the device rejoins before retiring the previous key."
    when "new_password"
      "Handrail can generate a 28-character password on the server. Check that the service accepts the new login after the secret sync."
    end
  end

  def manual
    case key
    when "new_password"
      "Use the Bitwarden password generator in #{item}. Change the service’s password and save the matching value in that vault item. Verify sign-in."
    when "replace_photos_key"
      "Use the VM’s backup configuration to replace both AWS values. Verify the photo and document backups."
    when "replace_aws_key"
      "In Vaultwarden, edit #{item}. Put the ID in Username and the secret in Password. Run the machine backup playbook if this key is used outside the cluster."
    else
      extra = item == "protonvpn-wireguard-vm" ? " Apply it on the VM as well." : " Verify the secret sync and service health."
      "Edit #{item} in Vaultwarden and replace the Password field.#{extra}"
    end
  end
end
