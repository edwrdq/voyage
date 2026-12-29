# frozen_string_literal: true

class AddPrizesAndGamesToSlackDrops < ActiveRecord::Migration[8.1]
  def change
    add_column :slack_drops, :prize, :integer, default: 0, null: false
    add_column :slack_drops, :shells, :integer, default: 0, null: false
    add_column :slack_drops, :game, :integer

    create_table :slack_drop_attempts do |t|
      t.references :slack_drop, null: false, foreign_key: true, index: false
      t.string :slack_id, null: false
      t.integer :round, default: 0, null: false
      t.jsonb :puzzle, default: {}, null: false
      t.boolean :solved, default: false, null: false
      t.timestamps

      t.index [ :slack_drop_id, :slack_id ], unique: true
    end

    add_index :shell_entries, [ :source_type, :source_id ], unique: true, where: "(kind = 2)",
              name: "index_shell_entries_on_slack_drop_source"
  end
end
