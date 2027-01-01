class RunsController < ApplicationController
  def index
    @history = ChangeHistory.load
  end
end
