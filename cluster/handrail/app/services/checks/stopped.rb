module Checks
  # What Handrail stopped and did not start again
  class Stopped < Base
    def initialize(namespace, label: "Deployments scaled to 0 by Handrail")
      @namespace = namespace
      @label = label
    end

    def look
      names = ::Actions::StartNamespace.pending(@namespace).keys
      names.any? ? info(names.join(", ")) : ok("Handrail has no pending deployment restores in #{@namespace}.")
    end
  end
end
