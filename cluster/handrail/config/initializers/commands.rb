# Whatever ran when the last pod stopped does not run any more
Rails.application.config.after_initialize do
  Commands.forget_unfinished if Rails.env.production? && defined?(Puma)
end
