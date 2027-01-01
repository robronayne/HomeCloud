module Checks
  # What the last test of the lockdown saw, in the words of the operator
  class Leak < Base
    def initialize(namespace, label: "Latest VPN leak test")
      @namespace = namespace
      @label = label
    end

    def look
      status = ::Kubernetes.get(:vpnegress, "vpn", namespace: @namespace)["status"] || {}
      lines = Array(status["conditions"]).map { |condition| "#{condition['type']}: #{condition['message']}" }
      lines.unshift("#{status['leaks']} test pods bypassed the VPN. #{status['tested']}") if status["leaks"]
      query = %({service="vpn-test", namespace="#{@namespace}"})
      logs = ::Loki.lines(query, since: 24.hours.ago, limit: 12).map { |line| "#{line.time.strftime('%d %b %H:%M:%S')}  #{line.text}" }
      sections = [["Kubernetes> GET #{::Kubernetes.path(:vpnegress, @namespace, 'vpn')}", *lines]]
      sections << ["LogQL> #{query}", *logs] if logs.any?
      transcript = sections.map { |section| section.join("\n") }.join("\n\n")
      lines.concat(logs)
      when_tested = status["testedAt"] ? "Tested #{ago(Time.zone.parse(status['testedAt']))}" : "Test time unavailable"
      case status["result"]
      when "Safe" then ok("The latest VPN egress test reported Safe. #{when_tested}.", lines:, transcript:)
      when "Leak" then bad("Pods reached the internet with your home address. #{when_tested}", lines:, transcript:)
      else waiting("#{when_tested}. No clear answer yet", lines:, transcript:)
      end
    end
  end
end
