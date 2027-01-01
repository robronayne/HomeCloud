class ApplicationController < ActionController::Base
  before_action :require_login

  rescue_from Actions::Base::Invalid, Commands::Busy do |error|
    render "commands/refused", status: :unprocessable_content, locals: { reason: error.message }
    Events.warn("command.refused", "Nothing was started: #{error.message}", action: params[:key], fingerprint: params[:fingerprint], by: device)
  end
  rescue_from ActiveRecord::RecordNotFound do
    render "shared/not_found", status: :not_found
  end

  helper_method :logged_in?

  private

  def require_login
    return if logged_in?

    session[:return_to] = request.fullpath if request.get? && !turbo_frame_request?
    redirect_to login_path
  end

  def logged_in? = Login.ready? && ActiveSupport::SecurityUtils.secure_compare(session[:login].to_s, Login.fingerprint)

  # Which device pressed the button, as far as the Tailscale address says
  def device = request.remote_ip

  def not_found = render("shared/not_found", status: :not_found)
end
