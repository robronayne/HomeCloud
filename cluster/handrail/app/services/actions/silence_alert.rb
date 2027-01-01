module Actions
  # Only from an alert, so it is not on the page with all the buttons
  class SilenceAlert < Base
    group "Alerts"
    title "Silence for 1 hour"
    about "No notifications for this alert."
    param :fingerprint, "Alert", /\A[0-9a-f]{1,32}\z/

    def self.title_for(_values) = title

    step "Create the silence" do
      next if dry

      alert = Alertmanager.alerts.find { |current| current.fingerprint == params[:fingerprint] }
      stop!("This alert is over already") unless alert
      Alertmanager.silence(alert, duration: 1.hour, comment: "From Handrail")
      say "Quiet until #{1.hour.from_now.strftime('%H:%M')}"
    end
  end
end
