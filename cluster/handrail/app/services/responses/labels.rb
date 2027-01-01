# The labels of the alert. They can come from log lines that anyone can cause, so whatever could end a
# text in a query is taken out
module Responses
  class Labels
    def initialize(alert)
      @alert = alert
    end

    def [](name) = @alert&.labels&.fetch(name.to_s, nil)&.gsub(/[^\p{Alnum} ._:@\/-]/, "")
  end
end
