Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  root "public/lodges#index"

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
