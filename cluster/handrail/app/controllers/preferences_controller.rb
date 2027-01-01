class PreferencesController < ApplicationController
  THEMES = %w[dark system light].freeze
  ZONES = ["UTC", *ActiveSupport::TimeZone.all.map(&:name)].uniq.freeze

  def show
    render "preferences/show"
  end

  def update
    values = DisplayPreferences.read(cookies.signed[:display])
    allowed = { theme: THEMES, zone: ZONES, minutes: NotificationSnooze::DURATIONS.keys,
                order: %w[priority newest oldest] }
    allowed.each do |field, choices|
      next unless params.key?(field)
      return head(:unprocessable_content) unless choices.include?(params[field])
      values[field.to_s] = params[field]
    end
    %w[compact trend log].each { |key| values[key] = params[key] == "1" if params.key?(key) }
    cookies.signed[:display] = { value: values.to_json, expires: 1.year.from_now, httponly: true, same_site: :lax, secure: request.ssl? }
    redirect_to settings_path, status: :see_other, notice: "Preferences saved"
  end
end
