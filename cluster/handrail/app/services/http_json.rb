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

  def request(message, uri, name:, token: nil, ca_file: nil, proxy: nil, timeout: 4)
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
    raise Unavailable, "#{name} answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    response.body.present? ? JSON.parse(response.body) || {} : {}
  rescue *ERRORS => error
    raise Unavailable, "#{name} does not answer (#{error.class.name.demodulize})"
  end
end
