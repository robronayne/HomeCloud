module Checks
  # The access log of Traefik has every page of the cluster. A page on the VM has a log of its own
  class GotIn < Base
    PATHS = "login|admin|identity/connect/token|api/auth|api/auth/login|rest/noauth/auth/password|account/login|api/auth/sign-in/email".freeze

    def initialize(address, page, label: "No successful login after the failed ones")
      @address = address
      @page = page
      @label = label
    end

    def look
      logins = %({service="traefik", job="access"} |= `"ClientHost":"#{@address}"` |= `"RequestHost":"#{@page}.` ) +
               %(|~ `"RequestMethod":"POST","RequestPath":"/(#{PATHS})"`)
      since = (alert&.starts_at || Time.current) - 1.hour
      tried = ::Loki.lines(logins, since:, limit: 500)
      failed = tried.select { |line| line.text.match?(/"DownstreamStatus":4\d\d/) }
      return unknown("No matching failed login requests for #{@page} in the Traefik log.") if failed.empty?

      worked = tried.select { |line| line.time >= failed.last.time && line.text.match?(/"DownstreamStatus":[23]\d\d/) }
      return ok("Traefik recorded #{failed.size} failed requests and no subsequent 2xx or 3xx login response for #{@page}.") if worked.empty?

      bad("Traefik recorded a 2xx or 3xx login response at #{worked.last.time.strftime('%H:%M')}. Verify the session in #{@page}.", label: "Possible sign-in after repeated failures")
    end
  end
end
