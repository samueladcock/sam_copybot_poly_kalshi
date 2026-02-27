ActiveAdmin.register AdminUser do
  permit_params :email, :password, :password_confirmation, :first_name, :last_name, :avatar, :role
  menu label: -> { inline_svg_tag('heroicons/user-group-outline.svg',class:"w-4 h-4 mr-1") + 'Admin Users' }

  index do
    selectable_column
    id_column
    column :name
    column :email
    column :role
    actions defaults: true do |admin_user|
      item 'Reset Password', generate_reset_token_admin_admin_user_path(admin_user), class: 'member_link'
    end
  end

  filter :email
  filter :role, as: :select, collection: AdminUser.roles

  form do |f|
    f.inputs do
      f.input :email
      f.input :first_name, as: :string
      f.input :last_name, as: :string
      f.input :role, as: :select, collection: AdminUser.roles.keys, include_blank: false
      if f.object.avatar.attached?
        image_tag f.object.avatar.variant(resize: "100x100")
      end
      f.input :avatar, as: :file
      if f.object.new_record?
        f.input :password
        f.input :password_confirmation
      end
    end
    f.actions
  end

  show do
    attributes_table do
      row :id
      row :email
      row :name
      row :role
      row :created_at
      row :updated_at
    end

    panel "Password Reset Tokens" do
      table_for admin_user.password_reset_tokens.order(created_at: :desc) do
        column "Token" do |token|
          if token.active?
            content_tag(:code, token.token, style: "font-size: 0.9em;")
          else
            content_tag(:code, token.token.first(20) + '...', style: "font-size: 0.9em; opacity: 0.5;")
          end
        end
        column "Status" do |token|
          if token.used?
            status_tag "Used", class: "status default"
          elsif token.expired?
            status_tag "Expired", class: "status error"
          else
            status_tag "Active", class: "status ok"
          end
        end
        column "Expires" do |token|
          if token.active?
            "#{time_ago_in_words(token.expires_at)} from now"
          else
            l(token.expires_at, format: :short)
          end
        end
        column "Created" do |token|
          l(token.created_at, format: :short)
        end
        column "Used" do |token|
          token.used_at ? l(token.used_at, format: :short) : '-'
        end
      end
    end
  end

  member_action :test_sentry, method: :post do
    Sentry.capture_message("Test Sentry event from #{current_admin_user.email}")
    redirect_to admin_admin_user_path(resource), notice: "Test event sent to Sentry."
  end

  action_item :test_sentry, only: :show, if: proc { current_admin_user.superadmin? } do
    link_to "Test Sentry", test_sentry_admin_admin_user_path(resource), method: :post, data: { confirm: "Send a test event to Sentry?" }
  end

  member_action :generate_reset_token, method: :get do
    @reset_token = resource.password_reset_tokens.create!
    render :generate_reset_token, layout: 'active_admin'
  end

  controller do
    def scoped_collection
      if current_admin_user.superadmin?
        super
      else
        super.where(id: current_admin_user.id)
      end
    end

    def create
      # Basic admins can create only BASIC admins
      unless current_admin_user.superadmin?
        params[:admin_user] ||= {}
        params[:admin_user][:role] = 'basic'
      end
      super
    end

    def destroy
      return head :forbidden unless current_admin_user.superadmin?
      super
    end
  end

end
