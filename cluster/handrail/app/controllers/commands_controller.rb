class CommandsController < ApplicationController
  def create
    alert = Alertmanager.alerts(with_closed: true).find { |item| item.fingerprint == params[:fingerprint] }
    unless alert && !alert.over? && alert.starts_at.utc.iso8601(6) == params[:occurrence] && (response = Responses.for(alert))
      raise Actions::Base::Invalid, "This incident has changed. Reopen it to check its status."
    end

    decision = IncidentDecision.new(response, Diagnosis.for(response).refresh.results)
    option = decision.authorize!(params[:key], params[:check])
    guide = RotationGuide.for(option, response)
    raise Actions::Base::Invalid, "Use the manual rotation instructions." if guide && !guide.automatic?(request)

    action = option.action

    values = params.fetch(:with, {}).permit(*action.params.map(&:name)).to_h.symbolize_keys
    if option.params.any? { |name, value| values[name].to_s != value.to_s }
      raise Actions::Base::Invalid, "The target changed. Review the incident again."
    end
    @command = Commands.start(action, values.merge(option.params), by: device, incident: [alert.fingerprint, alert.starts_at], alert: alert.name)
    render :show
  rescue Unavailable => error
    raise Actions::Base::Invalid, "#{error.message}, so nothing was started"
  end

  # Beside the command, and for a few minutes after it, so that you see what it did
  def evidence
    @command = Commands.find(params[:id])
    return head(:not_found) unless @command.is_a?(Command)

    @results = Checks.run(@command.evidence)
    @final = @command.finished_at && @command.finished_at < 3.minutes.ago
    render layout: false
  end

  # Asked for every second while it runs
  def show
    @command = Commands.find(params[:id])
    return render(:show, layout: request.headers["X-Poll"].blank?) if @command

    # It ran in a pod that is gone, and the database does not remember it
    render "commands/refused", status: :not_found, layout: request.headers["X-Poll"].blank?, locals: { reason: "Handrail restarted, and does not know how that ended" }
  end
end
