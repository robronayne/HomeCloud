# An action, and what it is for. What is left out of the parameters is asked on the page
module Responses
  Button = Data.define(:action, :params) do
    def missing = action.params.reject { |param| params.key?(param.name) }
  end
end
