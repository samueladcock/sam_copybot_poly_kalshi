ActiveAdmin.register Wallet do

  menu label: -> { inline_svg_tag('heroicons/wallet-outline.svg',class:"w-4 h-4 mr-1") + 'Wallet Watchlist' }
  # Specify parameters which should be permitted for assignment
  permit_params :label, :address, :note, :polymarket_username, :alchemy_auth_token

 
  actions :all, except: []

  # Add or remove filters to toggle their visibility
  filter :id
  filter :label
  filter :address
  filter :admin_user, as: :select, label: 'Admin User',
         collection: -> { AdminUser.order(:email).pluck(:email, :id) },
         if: proc { current_admin_user.superadmin? }
  filter :alchemy_webhook_status
  filter :created_at
  filter :updated_at

  # Add or remove columns to toggle their visibility in the index action
  index do
    selectable_column
    id_column
    column :polymarket_username
    column :address
    column('Webhook Status') do |w|
      if w.alchemy_webhook_status.present?
        color = case w.alchemy_webhook_status
        when 'active' then 'ok'
        when 'pending' then 'warning'
        when 'failed' then 'error'
        else 'default'
        end
        status_tag w.alchemy_webhook_status, class: "status #{color}"
      else
        status_tag 'not_configured', class: "status default"
      end
    end
    column :note
    actions
  end

  # Add or remove rows to toggle their visibility in the show action
  show do
    attributes_table_for(resource) do
      row :id
      row :polymarket_username
      row :address
      row :note
      row('Alchemy Auth Token') { |w| w.alchemy_auth_token.present? ? '••••••••' : 'Not set' }
      row('Webhook ID') { |w| w.alchemy_webhook_id || '-' }
      row('Webhook Status') do |w|
        if w.alchemy_webhook_status.present?
          color = case w.alchemy_webhook_status
          when 'active' then 'ok'
          when 'pending' then 'warning'
          when 'failed' then 'error'
          else 'default'
          end
          status_tag w.alchemy_webhook_status, class: "status #{color}"
        else
          status_tag 'not_configured', class: "status default"
        end
      end
      row('Webhook Error') { |w| w.alchemy_webhook_error || '-' }
      row('Webhook Created At') { |w| w.alchemy_webhook_created_at || '-' }
      row :created_at
      row :updated_at
    end
  end

  # Add or remove fields to toggle their visibility in the form
  form do |f|
    f.semantic_errors(*f.object.errors.attribute_names)
    f.inputs "Wallet Information" do
      f.input :polymarket_username, as: :string
      f.input :address, as: :string
      # f.input :note, as: :text
    end
    # f.inputs "Alchemy Webhook Configuration" do
    #   f.input :alchemy_auth_token, 
    #     as: :password, 
    #     hint: "Enter your Alchemy API auth token (optional - defaults to ALCHEMY_AUTH_TOKEN env var if not set). Get it from https://dashboard.alchemy.com/",
    #     input_html: { value: f.object.alchemy_auth_token }
    # end
    f.actions
  end

  # Member actions for webhook management
  member_action :recreate_webhook, method: :post do
    if resource.recreate_webhook!
      redirect_to resource_path(resource), notice: "Webhook recreated successfully!"
    else
      redirect_to resource_path(resource), alert: "Failed to recreate webhook: #{resource.alchemy_webhook_error}"
    end
  end

  # Add action buttons to show page
  action_item :recreate_webhook, only: :show do
    if resource.alchemy_webhook_id.present?
      link_to "Recreate Webhook", recreate_webhook_admin_wallet_path(resource), 
        method: :post, 
        class: "button",
        data: { confirm: "This will delete the existing webhook and create a new one. Continue?" }
    end
  end

  controller do
    def scoped_collection
      if current_admin_user.superadmin?
        super
      else
        super.where(admin_user_id: current_admin_user.id)
      end
    end

    def create
      build_resource
      resource.admin_user = current_admin_user
      super
    end
  end
end
