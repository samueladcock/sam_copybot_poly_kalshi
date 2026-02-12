class AdminRegistrationsController < ApplicationController
  layout "application"
  before_action :validate_invite_key

  def new
    @admin_user = AdminUser.new
  end

  def create
    @admin_user = AdminUser.new(admin_user_params)
    @admin_user.role = :basic

    respond_to do |format|
      if @admin_user.save
        sign_in(:admin_user, @admin_user)
        format.html { redirect_to admin_admin_users_path, notice: "Welcome! Your admin account has been created." }
        format.json { render json: { success: true }, status: :created }
      else
        flash.now[:alert] = @admin_user.errors.full_messages.to_sentence
        format.html { render :new, status: :unprocessable_entity }
        format.json { render json: { errors: @admin_user.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  private

  def admin_user_params
    params.require(:admin_user).permit(:email, :password, :password_confirmation, :first_name, :last_name)
  end

  def validate_invite_key
    expected = ENV['ADMIN_INVITE_KEY']
    provided = params[:key].presence || params[:invite_key].presence
    return true if expected.blank? # if not set, allow open registration

    unless ActiveSupport::SecurityUtils.secure_compare(provided.to_s, expected.to_s)
      respond_to do |format|
        # format.html do
        #   flash[:alert] = "Invalid or missing invite key."
        #   redirect_to new_admin_registration_path
        # end
        format.any { head :forbidden }
      end
    end
  end
end


