# For the cluster itself, over http and without a login
class InternalController < ActionController::Base
  skip_forgery_protection

  # Without the database it is still up, on purpose
  def up = head(:ok)

  def metrics
    AlertClosure.sweep
    Commands.save_again
    render plain: Metrics.render, content_type: "text/plain; version=0.0.4"
  end

  def alertmanager
    token = ENV["HANDRAIL_WEBHOOK_TOKEN"].to_s
    given = request.authorization.to_s.delete_prefix("Bearer ")
    return refuse(:unauthorized, "its token is wrong") unless token.length >= 20 && ActiveSupport::SecurityUtils.secure_compare(given, token)

    # Alertmanager tries again later if this does not say 200
    count = Database.try { SeenAlert.record(JSON.parse(request.raw_post)) }
    return refuse(:service_unavailable, "the database does not answer. It tries again") unless count

    Events.info("webhook.done", "Alertmanager sent #{count} alerts", count:)
    head :ok
  rescue JSON::ParserError, ArgumentError, KeyError => error
    refuse(:bad_request, "it cannot be read (#{error.class})")
  end

  private

  def refuse(status, why)
    Events.warn("webhook.refused", "The alerts of Alertmanager were not saved: #{why}", by: request.remote_ip)
    head status
  end
end
