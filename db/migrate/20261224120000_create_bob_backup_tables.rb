# frozen_string_literal: true

class CreateBobBackupTables < ActiveRecord::Migration[8.1]
  def change
    # Its own times say more than created_at and updated_at would.
    create_table :bob_backup_runs, id: :string, if_not_exists: true do |t| # rubocop:disable Rails/CreateTableWithTimestamps
      t.string :month, null: false
      t.string :state, null: false
      t.string :token, null: false
      t.datetime :started_at, null: false
      t.datetime :heartbeat_at, null: false
      t.datetime :sent_at
      t.datetime :finished_at
      t.string :reason
      t.bigint :bytes
      t.integer :files_count
      t.integer :missing_count
      t.integer :damaged_count

      t.index :month
      t.index :state, unique: true, where: "state = 'running'", name: 'index_bob_backup_runs_on_one_running'
    end

    create_table :bob_backup_notices, if_not_exists: true do |t|
      t.string :key, null: false, index: { unique: true }
      t.string :kind, null: false
      t.datetime :created_at, null: false
    end
  end
end
