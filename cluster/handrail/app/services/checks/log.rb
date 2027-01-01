module Checks
  class Log < Base
    # expect: :none is green without lines, :some is green with them. Without it, it only shows them
    def initialize(query, label:, expect: nil, hours: 24, limit: 20)
      @query = query
      @label = label
      @expect = expect
      @hours = hours
      @limit = limit
    end

    def look
      found = ::Loki.lines(@query, since: @hours.hours.ago, limit: @limit)
      lines = found.map { |line| "#{line.time.strftime('%d %b %H:%M:%S')}  #{shorten(line.text)}" }
      transcript = (["LogQL> #{@query}", *lines].join("\n") if lines.any?)
      case @expect
      when :none then found.empty? ? ok("Loki returned no matching entries in the last #{@hours} hours.") : bad("Last match #{ago(found.first.time)}", lines:, transcript:)
      when :some then found.any? ? ok("Loki returned matching entries in the last #{@hours} hours.", lines:, transcript:) : waiting("Nothing in the last #{@hours} hours")
      else info(found.empty? ? "Nothing in the last #{@hours} hours" : nil, lines:, transcript:)
      end
    end

    private

    # Traefik writes JSON. What was asked for says more than all of it
    def shorten(text)
      request = JSON.parse(text)
      return text unless request.is_a?(Hash) && request["RequestPath"]

      "#{request['DownstreamStatus']} #{request['RequestMethod']} #{request['RequestHost'].to_s.split('.').first}#{request['RequestPath']}"
    rescue JSON::ParserError
      text
    end
  end
end
