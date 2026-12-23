# frozen_string_literal: true

class AddTemplatesSharedWithTeam < ActiveRecord::Migration[8.1]
  def change
    add_column :templates, :shared_with_team, :boolean, default: false, null: false, if_not_exists: true
  end
end
