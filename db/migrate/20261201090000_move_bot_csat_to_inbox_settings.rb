class MoveBotCsatToInboxSettings < ActiveRecord::Migration[7.1]
  class MigrationInbox < ActiveRecord::Base
    self.table_name = 'inboxes'
  end

  def up
    account_id = Integer(ENV.fetch('OCA_BOT_ACCOUNT_ID', ''), exception: false)
    inbox_ids = ENV.fetch('OCA_BOT_CSAT_INBOX_IDS', '').split(',').filter_map { |id| Integer(id.strip, exception: false) }
    return unless account_id&.positive? && inbox_ids.any?

    minutes = Integer(ENV.fetch('OCA_BOT_CSAT_WAIT_MINUTES', '5'), exception: false)
    settings = { mode: 'in_chat', in_chat_enabled: true, wait_minutes: minutes&.between?(1, 1440) ? minutes : 5 }
    MigrationInbox.where(account_id: account_id, id: inbox_ids, channel_type: %w[Channel::WebWidget Channel::Whatsapp])
                  .where("NOT (csat_config ? 'mode')").find_each do |inbox|
      inbox.update!(csat_config: inbox.csat_config.merge(settings.stringify_keys), csat_survey_enabled: false)
    end
  end

  # Preserve saved Inbox settings across application rollbacks.
  def down; end
end
