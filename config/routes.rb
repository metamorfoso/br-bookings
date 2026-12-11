Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  root "public/lodges#index"

  namespace :admin do
    get "login", to: "sessions#new", as: :login
    post "login", to: "sessions#create"
    delete "logout", to: "sessions#destroy", as: :logout

    # Two-factor sign-in and self-service enrollment (architecture/13
    # section 6). The routes exist whether or not ADMIN_MFA_ENABLED is on, so
    # admins can enroll before the switch is flipped.
    get    "mfa",                to: "mfa#show",           as: :mfa
    post   "mfa",                to: "mfa#verify",         as: :verify_mfa
    get    "mfa/setup",          to: "mfa#setup",          as: :setup_mfa
    post   "mfa/setup",          to: "mfa#enable",         as: :enable_mfa
    get    "mfa/recovery_codes", to: "mfa#recovery_codes", as: :recovery_codes_mfa
    delete "mfa",                to: "mfa#destroy",        as: :disable_mfa

    root "dashboard#show"

    resources :bookings, only: %i[index show] do
      member do
        get  :cancel_form
        post :preview_cancel
        post :cancel
        post :record_payment
        post :mark_unpaid
        post :resend_link
        get  :edit_contact
        patch :update_contact
        post :complete
      end
    end

    resources :booking_events, only: :index
    resources :availability, only: %i[index show]
    resources :closures, only: %i[index new create destroy]

    resources :lodges, except: :show
    resources :beds, except: :show

    resources :policies, only: %i[index new create edit update]
    resources :pricing_tables, except: :show
    get "price_checker", to: "price_checker#show", as: :price_checker

    get "day_sheet", to: "day_sheet#show", as: :day_sheet
  end


  scope module: "public" do
    resources :lodges, only: [] do
      get :availability, on: :member
    end

    resources :bookings, only: [ :create ]

    post "bookings/review", to: "bookings#review", as: :review_bookings

    # Cancel is a sub-page of the access page, so the token stays on one
    # bearer surface. Both routes use the path token.
    get  "bookings/:token/cancel", to: "bookings#cancel_form", as: :cancel_booking,
         constraints: { token: /[A-Za-z0-9_-]+/ }
    post "bookings/:token/cancel", to: "bookings#cancel",
         constraints: { token: /[A-Za-z0-9_-]+/ }

    # Static routes must come before GET /bookings/:token, or the token
    # constraint swallows them.
    get  "bookings/payment", to: "payments#start", as: :start_booking_payment
    get  "bookings/payment/stub", to: "payments#stub", as: :stub_booking_payment
    get  "bookings/payment/status", to: "payments#status", as: :booking_payment_status
    post "bookings/pay", to: "payments#create", as: :booking_payment
    get  "bookings/payment/return", to: "payments#return", as: :booking_payment_return
    get  "bookings/:token", to: "bookings#show", as: :booking,
         constraints: { token: /[A-Za-z0-9_-]+/ }

    post   "member/verify", to: "member_sessions#create", as: :member_verify
    delete "member",        to: "member_sessions#destroy", as: :member_logout
  end

  # Stripe's authoritative fulfillment path. CSRF is exempted because the
  # signature is the authentication.
  post "webhooks/stripe", to: "webhooks/stripe#create", as: :stripe_webhook
end
