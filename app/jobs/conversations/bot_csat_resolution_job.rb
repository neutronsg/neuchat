class Conversations::BotCsatResolutionJob < ApplicationJob
  queue_as :low

  def perform
    Conversation.where(bot_csat_deadline_at: ..Time.current).order(:bot_csat_deadline_at)
                .limit(Limits::BULK_ACTIONS_LIMIT).each { |conversation| Conversations::BotCsat.new(conversation).expire }
  end
end
