# frozen_string_literal: true

# BOB Pro: the same request archives a document or template, or deletes it for good (permanently=true). Each is its own
# permission, so a Member can archive their own and delete nothing.
module ArchiveOrDelete
  private

  def permanently?
    params[:permanently].in?(['true', true])
  end

  def authorize_archive_or_delete!(record)
    authorize!(permanently? ? :destroy : :archive, record)
  end
end
