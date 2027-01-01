# Something that Handrail asks does not answer. A check then says "unknown", and the page still works
class Unavailable < StandardError
  attr_reader :details

  def initialize(message = nil, **details)
    super(message)
    @details = details
  end
end
