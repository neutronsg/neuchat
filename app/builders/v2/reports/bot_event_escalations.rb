class V2::Reports::BotEventEscalations
  def initialize(account, outcome_scope)
    @account = account
    @outcome_scope = outcome_scope
  end

  def entries
    @entries ||= cohort_events.where(kind: 'support_draft_provided')
                              .where.not(user_message_id: nil).where.not(offer_message_id: nil)
                              .where(verified_chain)
                              .order(:occurred_at, :message_id)
                              .group_by(&:conversation_id)
                              .transform_values { |drafts| drafts.map { |draft| entry(draft) } }
  end

  def tracked_count
    cohort_events.where(kind: 'reply_observed').distinct.count(:conversation_id)
  end

  private

  def cohort_events
    BotBusinessEvent.joins(:message).where(account_id: @account.id, conversation_id: @outcome_scope.select(:conversation_id))
                    .where(messages: { private: false }).where.not(messages: { status: :failed })
  end

  def verified_chain
    <<~SQL.squish
      EXISTS (
        SELECT 1 FROM bot_business_events offer
        JOIN messages offer_message ON offer_message.id = offer.message_id AND offer_message.status <> #{Message.statuses.fetch('failed')}
        JOIN bot_business_events acceptance ON acceptance.offer_message_id = offer.message_id
        JOIN messages acceptance_reply ON acceptance_reply.id = acceptance.message_id
          AND acceptance_reply.status <> #{Message.statuses.fetch('failed')}
        JOIN messages user_reply ON user_reply.id = acceptance.user_message_id
        WHERE offer.kind = 'support_draft_offered'
          AND offer.message_id = bot_business_events.offer_message_id
          AND offer.account_id = bot_business_events.account_id
          AND offer.conversation_id = bot_business_events.conversation_id
          AND NOT offer_message.private AND NOT acceptance_reply.private
          AND acceptance.kind = 'support_draft_accepted'
          AND acceptance.account_id = offer.account_id AND acceptance.conversation_id = offer.conversation_id
          AND acceptance.user_message_id = bot_business_events.user_message_id
          AND user_reply.conversation_id = offer.conversation_id AND NOT user_reply.private
          AND user_reply.message_type = #{Message.message_types.fetch('incoming')}
          AND offer.message_id < acceptance.user_message_id AND acceptance.user_message_id < bot_business_events.message_id
          AND acceptance.message_id <= bot_business_events.message_id
      )
    SQL
  end

  def entry(draft)
    { 'at' => draft.occurred_at.iso8601, 'reason' => draft.reason, 'destination' => 'oca_support',
      'consentMessageId' => draft.user_message_id, 'message_id' => draft.message_id }
  end
end
