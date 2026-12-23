# frozen_string_literal: true

class TemplatesVersionsController < ApplicationController
  load_and_authorize_resource :template

  # BOB Pro: earlier versions are for people who can edit the template, not for everyone it is shared with.
  before_action { authorize!(:update, @template) }

  def index
    versions = @template.template_versions.order(id: :desc).preload(:author)

    render json: versions.as_json(TemplateVersions::SERIALIZE_PARAMS)
  end

  def show
    version = @template.template_versions.find(params[:id])

    render json: TemplateVersions.serialize(version)
  end

  def create
    TemplateVersions.find_or_create_for(@template, author: current_user)

    head :ok
  end
end
