# frozen_string_literal: true

# BOB Pro: an Admin shares a template with the whole team, or takes that back.
class TemplatesTeamSharingController < ApplicationController
  load_and_authorize_resource :template

  before_action { authorize!(:share_with_team, @template) }

  def update
    shared = ActiveModel::Type::Boolean.new.cast(params[:shared_with_team]) == true

    @template.with_lock do
      @addresses = HiddenCopies.parse_template(@template)

      # A hidden-copy address on a shared template gets everyone's signed documents, so the Admin decides on it first.
      return ask_about_addresses if shared && !@template.shared_with_team? && @addresses.present? && !decided?

      HiddenCopies.assign_template(@template, kept_addresses) if shared && decided?

      @template.update!(shared_with_team: shared)
    end

    redirect_to template_path(@template), notice: I18n.t('changes_have_been_saved')
  end

  private

  def ask_about_addresses
    @refused_addresses = HiddenCopies.not_allowed(@template.account_id, @addresses)

    render turbo_stream: turbo_stream.replace(:modal, template: 'templates_team_sharing/show'),
           status: :unprocessable_content
  end

  # The answer counts only for the addresses the Admin was shown.
  def decided?
    params[:hidden_copy].in?(%w[keep clear]) && params[:addresses].to_s == @addresses.join(', ')
  end

  def kept_addresses
    return [] if params[:hidden_copy] == 'clear'

    @addresses - HiddenCopies.not_allowed(@template.account_id, @addresses)
  end
end
