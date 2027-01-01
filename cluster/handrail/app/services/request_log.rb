module RequestLog
  class << self
    attr_accessor :on # For the tests
  end

  module_function

  def write(event)
    request = event.payload
    error = request[:exception_object]
    status = request[:status] || (error ? ActionDispatch::ExceptionWrapper.status_code_for_exception(error.class.name) : 0)
    # Without what comes after the "?"
    path = request[:path].to_s.split("?").first
    fields = { method: request[:method], path:, status:, seconds: (event.duration / 1000).round(2), by: request[:request]&.remote_ip }
    return Events.crash("request.failed", "#{request[:method]} #{path} failed", error, **fields) if error && status >= 500

    level = status >= 500 ? :error : status >= 400 ? :warn : routine?(request, path) ? :debug : :info
    Events.write(level, "request", "#{request[:method]} #{path} #{status}", **fields, error: error&.class&.name)
  end

  def routine?(request, path) = Handrail::INTERNAL_PATHS.match?(path) || path.end_with?("/evidence") || request[:headers]&.[]("X-Poll").present?
end
