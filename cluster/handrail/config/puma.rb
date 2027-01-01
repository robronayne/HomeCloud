# One process, because commands that run are kept in its memory. That also saves memory on the Pi
threads 2, 8
port ENV.fetch("PORT", 3000)
environment ENV.fetch("RAILS_ENV", "production")
