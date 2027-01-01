module Actions
  # What the three buttons for a device have in common
  module Tailnet
    ADDRESS = /\A100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\z/

    def self.included(action)
      action.group "Tailscale"
      action.param :address, "Tailscale address", ADDRESS, hint: "Such as 100.76.204.83"
      action.evidence do |values|
        [Checks::Device.new(values[:address]),
         Checks::Log.new(%({service="traefik", job="access"} |= "#{values[:address]}"), label: "Latest requests from this device, last hour", hours: 1, limit: 8)]
      end
      action.step "Find the device" do
        next if dry

        @device = Tailscale.device(params[:address]) || stop!("No device on your tailnet has this address any more")
        say "#{@device['hostname']}, #{@device['os']}, of #{@device['user']}"
        stop!("This device is running the current Handrail session.") if params[:address] == @command.by
        stop!("Handrail cannot remove tagged infrastructure devices.") if Array(@device["tags"]).any?
      end
    end
  end
end
