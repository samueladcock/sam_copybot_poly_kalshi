class PasswordResetsController < ApplicationController
  layout 'application'

  def show
    @token = PasswordResetToken.find_by(token: params[:token])
    
    if @token.nil?
      flash[:error] = "Invalid password reset token."
      redirect_to new_admin_user_session_path
      return
    end
    
    if @token.used?
      flash[:error] = "This password reset token has already been used."
      redirect_to new_admin_user_session_path
      return
    end
    
    if @token.expired?
      flash[:error] = "This password reset token has expired."
      redirect_to new_admin_user_session_path
      return
    end
    
    @admin_user = @token.admin_user
  end

  def update
    @token = PasswordResetToken.find_by(token: params[:token])
    
    if @token.nil?
      flash[:error] = "Invalid password reset token."
      redirect_to new_admin_user_session_path
      return
    end
    
    if @token.used?
      flash[:error] = "This password reset token has already been used."
      redirect_to new_admin_user_session_path
      return
    end
    
    if @token.expired?
      flash[:error] = "This password reset token has expired."
      redirect_to new_admin_user_session_path
      return
    end
    
    @admin_user = @token.admin_user
    
    if params[:password].blank?
      flash.now[:error] = "Password cannot be blank."
      render :show
      return
    end
    
    if params[:password] != params[:password_confirmation]
      flash.now[:error] = "Password and confirmation do not match."
      render :show
      return
    end
    
    if params[:password].length < 6
      flash.now[:error] = "Password must be at least 6 characters long."
      render :show
      return
    end
    
    # Update password
    if @admin_user.update(password: params[:password], password_confirmation: params[:password_confirmation])
      # Mark token as used
      @token.mark_as_used!
      
      # Sign in the user
      sign_in(@admin_user)
      
      flash[:success] = "Your password has been reset successfully!"
      redirect_to admin_root_path
    else
      flash.now[:error] = @admin_user.errors.full_messages.join(", ")
      render :show
    end
  end
end

