Rails.application.routes.draw do
  # Staff surface — the flat app. subdomain (plan §4 Option C). Matched on
  # the FIRST subdomain label (not request.subdomain, which joins them all)
  # so multi-level test hosts like app.lvh.me behave like app.openvisit.ca.
  constraints ->(req) { req.subdomains.first == "app" } do
    scope module: :staff do
      resource :session, only: %i[ new create destroy ]
      resources :passwords, param: :token, only: %i[ new create edit update ]
      resource :totp_challenge, only: %i[ new create ]
      resource :totp_enrollment, only: %i[ new create ]
      resource :recovery_codes, only: %i[ show create ]
      resources :users, only: %i[ index new create ] do
        resource :two_factor_reset, only: :create
        member do
          post :deactivate
          post :reactivate
          post :regenerate_invitation
          post :make_bookable
          post :remove_bookable
        end
      end
      resources :invitations, param: :token, only: %i[ edit update ]
      resources :locations, only: %i[ index new create edit update ]
      resources :services do
        # shallow: overrides are created from a service's show page, then
        # addressed by their own id.
        resources :practitioner_services, only: %i[ create update destroy ], shallow: true
      end
      resources :patients do
        member do
          post :restore
        end
      end
      resources :appointments, only: %i[ new create show edit update ] do
        collection do
          get :patient_picker
        end
        member do
          post :cancel
          post :transition
        end
      end
      get "calendar" => "calendar#show"
      root "dashboard#show", as: :staff_root
    end
  end

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Public tenant surface root (clinic subdomains + apex landing).
  root "home#index"
end
