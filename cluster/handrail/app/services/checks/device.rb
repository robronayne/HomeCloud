module Checks
  class Device < Base
    # The networks of the house
    PLACES = {
      "10.78.0.0/16" => "The address belongs to the VM network or a local client outside Tailscale.",
      "10.42.0.0/15" => "The address belongs to the cluster network.",
      "10.77.0.0/24" => "The address belongs to the cluster network.",
      "192.168.0.0/16" => "The address belongs to the home LAN. Check the router lease table."
    }.freeze

    def initialize(address, label: "Tailscale device with this address")
      @address = address
      @label = label
    end

    def look
      place = PLACES.find { |network, _| IPAddr.new(network).include?(IPAddr.new(@address)) }&.last
      return info(place, label: @address) if place

      return unknown("The address is outside the known local and Tailscale ranges.", label: @address) unless @address.match?(::Actions::Tailnet::ADDRESS)

      row = ::Prometheus.query(%(tailnet_device_online{address="#{@address}"})).first
      return bad("No matching Tailscale device metric is available.", label: @address) unless row

      ok("Tailscale lists #{@address}, #{row.labels['os']}, #{row.value == 1 ? 'online now' : 'offline'}", label: row.labels["device"])
    rescue IPAddr::Error
      unknown("Invalid IP address.")
    end
  end
end
