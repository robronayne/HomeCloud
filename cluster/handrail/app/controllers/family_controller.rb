# Optional household status page. Only signed-in incident responders may run commands.
class FamilyController < ApplicationController
  skip_before_action :require_login
  before_action :require_enabled
  rate_limit to: 6, within: 10.minutes, only: :create, with: -> { redirect_to family_path, alert: "Please wait a few minutes before you try again." }

  layout "family"
  def show
    @services = services
    @up = up
  end

  def create
    service = services.find { |candidate| candidate[:name] == params[:service] }
    return redirect_to(family_path, alert: "Please choose one from the list.") unless service

    if params[:do] == "tell"
      Ntfy.send_message("#{service[:name]} is not working", "Someone at home asks for help. From #{device}")
      redirect_to family_path, notice: "#{owner} got a message about #{service[:name]}."
    else
      head :unprocessable_content
    end
  rescue Unavailable, Actions::Base::Invalid, Commands::Busy => error
    Events.error("family.failed", "Somebody at home asked for help, and the message was not sent: #{error.message}", service: service&.fetch(:name), by: device)
    redirect_to family_path, alert: "That did not work. Please tell #{owner} in person."
  end

  helper_method :owner

  private

  def require_enabled = Settings[:family][:enabled] || not_found
  def services = Settings[:family][:services]
  def owner = Settings[:family][:owner]

  def up
    Prometheus.query(%(monitor_status{monitor_type!="group"})).to_h { |row| [row.labels["monitor_name"], row.value == 1] }
  rescue Unavailable
    {}
  end
end
