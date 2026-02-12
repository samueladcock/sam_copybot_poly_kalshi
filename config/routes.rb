Rails.application.routes.draw do
  
  devise_for :admin_users, ActiveAdmin::Devise.config
  ActiveAdmin.routes(self)

  match "/webhooks/alchemy", to: "webhooks#alchemy", via: [:get, :post]

  # Basic admin self-registration
  get  "/admin/register", to: "admin_registrations#new",   as: :new_admin_registration
  post "/admin/register", to: "admin_registrations#create", as: :admin_registration

  # Password reset without email
  get  "/reset_password/:token", to: "password_resets#show", as: :reset_password
  post "/reset_password/:token", to: "password_resets#update"

  root to: redirect('/admin')

  get "/search", to: "h1rails/demos#search"

  draw :h1_demo_routes
  draw :h1_expo_routes 
  draw :livecode_routes

  devise_for :users, controllers: {
    sessions:       'users/sessions',
    registrations:  'users/registrations',
    passwords:      'users/passwords',
  }

end