# frozen_string_literal: true

class ProfileController < ApplicationController
  before_action do
    authorize!(:manage, current_user)
  end

  def index; end

  def update_contact
    # BOB Pro: a matching email is taken as proof of who someone is, so only an Admin can change one.
    raise CanCan::AccessDenied, I18n.t('only_an_admin_can_change_an_email') if email_change_refused?

    if current_user.update(contact_params)
      if current_user.try(:pending_reconfirmation?) && current_user.previous_changes.key?(:unconfirmed_email)
        SendConfirmationInstructionsJob.perform_async('user_id' => current_user.id)

        redirect_to settings_profile_index_path,
                    notice: I18n.t('a_confirmation_email_has_been_sent_to_the_new_email_address')
      else
        redirect_to after_contact_update_path, notice: I18n.t('contact_information_has_been_update')
      end
    else
      render :index, status: :unprocessable_content
    end
  end

  def update_password
    if current_user.update_with_password(password_params)
      bypass_sign_in(current_user)
      redirect_to settings_profile_index_path, notice: I18n.t('password_has_been_changed')
    else
      render :index, status: :unprocessable_content
    end
  end

  private

  def email_change_refused?
    return false if current_user.active_admin? || contact_params[:email].nil?

    !current_user.email.casecmp?(contact_params[:email].strip)
  end

  def after_contact_update_path
    return settings_profile_index_path unless HiddenCopies.left_behind?(current_user)

    settings_hidden_copies_path(email: current_user.email_previously_was)
  end

  def contact_params
    params.require(:user).permit(:first_name, :last_name, :email)
  end

  def password_params
    params.require(:user).permit(:password, :password_confirmation, :current_password)
  end
end
