# One password, from the item handrail-login in Vaultwarden
module Login
  module_function

  def password = ENV["HANDRAIL_PASSWORD"].to_s
  # An empty password must never be one that works
  def ready? = password.length >= 12
  def correct?(given) = ready? && ActiveSupport::SecurityUtils.secure_compare(given.to_s, password)
  # Kept in the cookie. Another password makes every login of before invalid
  def fingerprint = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "login:#{password}")
end
