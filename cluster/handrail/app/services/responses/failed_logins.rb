module Responses
  class FailedLogins < Base
    title "Repeated sign-in failures"
    alerts "FailedLogins"
    about "Check the source address and look for subsequent successful requests in Traefik."

    def tailnet = (ip if ip&.match?(Actions::Tailnet::ADDRESS))
    # The cluster restarts its own pages, and the VM its containers
    def container = ({ "bookshelf" => "readarr", "immich" => "immich_server" }.fetch(page, page) if page)
    def password_item = "#{page}-login".then { |item| item if Vault.items.dig(item, :kind) == "password" }

    def independent_fixes
      return {} unless bad?(:got_in) && password_item && tailnet && ok?(:device) && !says?(:device, /offline/)

      { requests: :sign_out_device }
    end

    check(:device) { Checks::Device.new(ip) }
    check(:got_in) { Checks::GotIn.new(ip, page) }
    check(:tried) { Checks::Graph.new(%(sum(rate(traefik_service_requests_total{code=~"4..", service=~".*#{page}.*"}[5m])) * 60), label: "HTTP 4xx responses from #{page} per minute", hours: 6, digits: 1) }
    check(:requests) { Checks::Log.new(%({service="traefik", job="access"} |= "#{ip}"), label: "Latest requests from #{ip}, last 3 h", hours: 3, limit: 20) }

    cause(:got_in, try: %i[new_password]) { "Traefik recorded a possible sign-in after repeated failures. If it was unexpected, rotate the password and review the device." if bad?(:got_in) && password_item }
    cause(:got_in, try: %i[sign_out_device]) { "A login request returned a 2xx or 3xx response. If unrecognized, sign the device out and rotate the password in the affected service." if bad?(:got_in) && tailnet && ok?(:device) }
    cause(:got_in) { "Review the possible sign-in and rotate the password in the affected service if needed." if bad?(:got_in) }
    cause(:requests) { "The source address belongs to a local network. Check for clients using outdated credentials." if !tailnet && state(:device) == :info }
    cause(:requests) { "The source address is outside the known LAN, cluster and Tailscale ranges. Review how it reached #{page}." unless tailnet }
    cause(:device) { "The device is offline. Review the last requests before taking further action." if says?(:device, /offline/) }
    cause(:device) { "The source address has no matching device in the current Tailscale metrics." if bad?(:device) }
    cause(:requests, try: %i[sign_out_device remove_device]) { "The address matches a Tailscale device. Traefik recorded failed attempts without a subsequent successful login. Sign out the device if the attempts were unexpected." if ok?(:device) && ok?(:got_in) }

    option(:sign_out_device, address: :tailnet) { tailnet }
    option(:remove_device, address: :tailnet) { tailnet }
    option(:suspend_person, address: :tailnet) { tailnet }
    option(:new_password, item: :password_item) { password_item }
    option(:restart_container, container: :container) { Settings[:vm][:containers].include?(container) }
    option :restore_person
  end
end
