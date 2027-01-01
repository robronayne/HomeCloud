class SessionsController < ApplicationController
  skip_before_action :require_login
  # Loki counts wrong ones too, and sends the alert FailedLogins
  rate_limit to: 5, within: 1.minute, only: :create, with: -> { refuse("Too many attempts. Wait a minute", :too_many_requests) }

  def new
    redirect_to root_path if logged_in?
  end

  def create
    return refuse("There is no password yet. See the README of the handrail chart", :service_unavailable) unless Login.ready?
    return refuse("That is not the password", :unauthorized) unless Login.correct?(params[:password])

    target = session[:return_to]
    reset_session
    session[:login] = Login.fingerprint
    Events.info("login.done", "Signed in from #{device}", by: device)
    redirect_to target.to_s.start_with?("/") && !target.start_with?("//") ? target : root_path
  end

  def destroy
    reset_session
    redirect_to login_path, status: :see_other
  end

  private

  def refuse(text, status)
    @refused = text
    Events.warn("login.refused", "No sign-in from #{device}: #{text}", by: device)
    render :new, status:
  end
end
