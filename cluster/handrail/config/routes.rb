Rails.application.routes.draw do
  root "now#show"

  get "login", to: "sessions#new"
  post "login", to: "sessions#create"
  delete "login", to: "sessions#destroy"

  get "alerts/:fingerprint", to: "now#alert", as: :alert, constraints: { fingerprint: /[0-9a-f]{1,32}/ }

  post "alerts/:fingerprint/snooze", to: "snoozes#create", as: :alert_snooze, constraints: { fingerprint: /[0-9a-f]{1,32}/ }
  post "alerts/:fingerprint/close", to: "closures#create", as: :alert_closure, constraints: { fingerprint: /[0-9a-f]{1,32}/ }
  post "alerts/:fingerprint/resolve", to: "closures#resolve", as: :alert_resolution, constraints: { fingerprint: /[0-9a-f]{1,32}/ }
  post "alerts/close", to: "closures#all", as: :alert_closures
  post "alerts/:fingerprint/commands", to: "commands#create", as: :alert_commands, constraints: { fingerprint: /[0-9a-f]{1,32}/ }
  resources :commands, only: :show do
    member { get :evidence }
  end
  resources :runs, only: :index
  get "settings", to: "preferences#show"
  post "settings", to: "preferences#update"

  get "family", to: "family#show"
  post "family", to: "family#create"

  # From inside the cluster, see config/initializers/security.rb
  get "up", to: "internal#up"
  get "metrics", to: "internal#metrics"
  post "hooks/alertmanager", to: "internal#alertmanager"
end
