# frozen_string_literal: true

# BOB Pro: after an Admin changes someone's login email, shows where the old one still gets hidden copies.
class HiddenCopiesController < ApplicationController
  before_action { authorize!(:manage, current_account) }

  def show
    @templates, @account_config = HiddenCopies.using(current_account, params[:email])
  end

  def destroy
    HiddenCopies.clear(current_account, params[:email])

    redirect_to settings_users_path, notice: I18n.t('changes_have_been_saved')
  end
end
