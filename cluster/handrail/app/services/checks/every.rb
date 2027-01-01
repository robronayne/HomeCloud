module Checks
  # All objects of one kind. Without "is", they have to say that they are ready
  class Every < Base
    def initialize(kind, label:, is: nil, condition: "Ready", except: nil)
      @kind = kind
      @label = label
      @is = is
      @except = except
      @condition = condition
    end

    def look
      objects = ::Kubernetes.list(@kind).reject { |object| @except && full_name(object) == @except }
      wrong = objects.reject do |object|
        @is ? @is.all? { |field, value| object.dig("status", field.to_s).to_s == value.to_s } : ::Kubernetes.true?(object, @condition)
      end
      if wrong.empty?
        expected = @is ? @is.map { |key, value| "#{key}=#{value}" }.join(", ") : "#{@condition}=True"
        return ok("No matching #{@kind} resources to check.") if objects.empty?

        return ok("Kubernetes reports #{expected} for all #{objects.size} #{@kind} resources checked.")
      end

      bad("#{wrong.size} of #{objects.size} not #{@is ? @is.values.join(" ") : @condition}", lines: wrong.map { |object| full_name(object) })
    end

    private

    def full_name(object) = object["metadata"].values_at("namespace", "name").compact.join("/")
  end
end
