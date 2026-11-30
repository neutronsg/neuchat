class CreateBotBusinessEvents < ActiveRecord::Migration[7.1]
  def change
    create_table :bot_business_events do |t|
      t.references :account, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :conversation, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :message, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :source, null: false
      t.bigint :user_message_id
      t.bigint :offer_message_id
      t.string :reason
      t.datetime :occurred_at, null: false

      t.index [:message_id, :kind], unique: true
      t.index [:account_id, :conversation_id, :kind], name: 'index_bot_business_events_on_account_conversation_kind'
    end
  end
end
