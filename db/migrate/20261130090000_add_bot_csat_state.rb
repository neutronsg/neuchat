class AddBotCsatState < ActiveRecord::Migration[7.1]
  def change
    add_column :conversations, :bot_csat_message_id, :bigint
    add_column :conversations, :bot_csat_deadline_at, :datetime
    add_index :conversations, :bot_csat_deadline_at, where: 'bot_csat_deadline_at IS NOT NULL'
  end
end
