require "net/http"

# Asks for JSON, and gives up quickly
module HttpJson
  ERRORS = [SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError,
            Net::HTTPBadResponse, JSON::ParserError].freeze

  module_function

  def get(url, params: {}, **options)
    uri = URI(url)
    uri.query = URI.encode_www_form(params) if params.any?
    request(Net::HTTP::Get.new(uri), uri, **options)
  end

  def post(url, body, **options)
    uri = URI(url)
    message = Net::HTTP::Post.new(uri, "Content-Type" => "application/json")
    message.body = body.to_json
    request(message, uri, **options)
  end

  def form(url, values, **options)
    uri = URI(url)
    message = Net::HTTP::Post.new(uri)
    message.set_form_data(values)
    request(message, uri, **options)
  end

  def delete(url, **options)
    uri = URI(url)
    request(Net::HTTP::Delete.new(uri), uri, **options)
  end

  def request(message, uri, name:, token: nil, ca_file: nil, proxy: nil, timeout: 4, secret_answer: false)
    started = Database.monotonic
    message["Authorization"] = "Bearer #{token}" if token
    message["Accept"] = "application/json"
    message["User-Agent"] = "handrail"
    through = proxy.present? ? URI(proxy) : nil
    http = Net::HTTP.new(uri.host, uri.port, through&.host, through&.port)
    http.use_ssl = uri.scheme == "https"
    http.ca_file = ca_file if ca_file
    http.open_timeout = [timeout, 2].min
    http.read_timeout = timeout
    response = http.start { |connection| connection.request(message) }
    unless response.is_a?(Net::HTTPSuccess)
      text = "#{name} answered #{response.code}"
      raise Unavailable.new(text, **report(message, uri, started, name, text, status: response.code.to_i, output: (Events.tail(response.body, most: 600) unless secret_answer)))
    end

    # What changes something is worth a line. The rest is asked all the time
    level = message.is_a?(Net::HTTP::Get) ? :debug : :info
    Events.write(level, "http.done", "#{name} answered #{message.method} #{uri.path}", service: name, method: message.method, status: response.code.to_i, seconds: Shell.seconds_since(started))
    response.body.present? ? JSON.parse(response.body) || {} : {}
  rescue *ERRORS => error
    text = "#{name} does not answer (#{error.class.name.demodulize})"
    raise Unavailable.new(text, **report(message, uri, started, name, text, output: error.message))
  end

  # Never the body that was sent, which can be a new password. The query of Prometheus or Loki says what was asked
  def report(message, uri, started, name, text, **more)
    query = URI.decode_www_form(uri.query.to_s).to_h["query"]
    details = { failed_at: name.downcase, reason: more[:status] ? "status #{more[:status]}" : "no answer" }
    Events.failure("http.failed", "#{text}: #{message.method} #{uri.host}#{uri.path}", service: name, method: message.method, url: "#{uri.scheme}://#{uri.host}:#{uri.port}#{uri.path}",
                   query:, seconds: Shell.seconds_since(started), **details, **more)
    details
  end
end
