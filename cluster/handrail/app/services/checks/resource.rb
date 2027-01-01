module Checks
  # What an object in Kubernetes says about itself in its status
  class Resource < Base
    # today: a time in the status that has to be from today, or from after the run began
    # condition: the type of a condition that has to be True
    def initialize(kind, name, label:, namespace: nil, is: {}, today: nil, condition: nil)
      @kind = kind
      @name = name
      @namespace = namespace
      @label = label
      @is = is
      @today = today
      @condition = condition
    end

    def look
      object = ::Kubernetes.get(@kind, @name, namespace: @namespace)
      status = object["status"] || {}
      if @condition && !::Kubernetes.true?(object, @condition)
        return bad(::Kubernetes.condition(object, @condition)&.fetch("message", nil) || "No #{@condition} condition reported")
      end
      if @today
        time = status[@today.to_s]&.then { |text| Time.zone.parse(text) }
        since = [started_at, Time.current].compact.min.beginning_of_day
        return waiting("The last time was #{ago(time)}") unless time && time >= since
      end
      wrong = @is.reject { |field, value| status[field.to_s].to_s == value.to_s }
      if wrong.empty?
        details = @is.map { |key, value| "#{key}=#{value}" }
        details << "#{@condition}=True" if @condition
        details << "#{@today} updated #{ago(time)}" if @today
        target = [@namespace, @name].compact.join("/")
        return ok("Kubernetes returned #{@kind} #{target}#{details.any? ? " with #{details.join(', ')}" : ''}.")
      end

      reason = Array(status["conditions"]).reverse.find { |condition| condition["status"] == "False" }&.fetch("message", nil)
      now = wrong.keys.map { |field| status[field.to_s].presence || "no answer yet" }.join(", ")
      wrong.keys.any? { |field| status[field.to_s].present? } ? bad([now, reason].compact.join(". ")) : waiting(reason || now)
    end
  end
end
