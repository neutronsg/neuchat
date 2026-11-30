class Conversations::BotBusinessActivity
  DEFAULT_SUPPORT_EMAIL = 'oca.support@changiairport.com'.freeze
  GUIDANCE = { 'company_admin' => 'company_admin_guidance', 'hr' => 'hr_admin_guidance' }.freeze

  def initialize(conversation)
    @conversation = conversation
  end

  def record(message, trigger)
    @message = message
    @trigger = trigger
    data = message.content_attributes['bot_business_activity']
    activity = data.is_a?(Hash) && data['version'] == 1 ? data : nil
    @events = []
    content = message.content.to_s
    add('support_email_provided', 'message_content') if self.class.support_email?(content, activity&.fetch('supportEmail', nil))
    observed_activity(activity, content) if activity
    BotBusinessEvent.insert_all(@events, unique_by: [:message_id, :kind]) if @events.any?
  end

  def self.support_email?(content, configured_email = nil)
    email = configured_email.presence || DEFAULT_SUPPORT_EMAIL
    return false unless email.is_a?(String) && email.match?(/\A[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\z/i)

    content.match?(/(?<![A-Z0-9._%+@-])#{Regexp.escape(email)}(?![A-Z0-9_@-]|\.[A-Z0-9])/i)
  end

  def self.support_draft?(content, notices: [])
    body = content.rstrip
    notices.compact_blank.each { |notice| body = body.delete_suffix(notice).rstrip }
    body.match?(/^[^\S\r\n]*(?:\*\*)?Subject:(?:\*\*)?[^\S\r\n]*\S/i) &&
      body.match?(/^[^\S\r\n]*Hello OCA Support[,!]\s*\r?\n\s*\S/i)
  end

  private

  def observed_activity(activity, content)
    add('reply_observed', 'message_record')
    Array(activity['contactAdvice']).uniq.each do |route|
      kind = GUIDANCE[route]
      add(kind, 'bot_decision') if kind
    end
    attrs = @message.content_attributes
    outcome = attrs['bot_outcome']
    escalation = outcome['escalation'] if outcome.is_a?(Hash)
    if escalation.is_a?(Hash) && escalation.values_at('stage', 'destination') == %w[offered oca_support]
      add('support_draft_offered', 'bot_decision', reason: escalation['reason'])
    end
    offer = matched_offer(activity['supportDraftConsent'])
    if offer
      add('support_draft_accepted', 'bot_decision', offer_message_id: offer.message_id, user_message_id: @trigger.id, reason: offer.reason)
    end
    disclosure = attrs['bot_ai_disclosure']
    notices = [disclosure.present? ? "<#{disclosure}>" : nil, attrs['bot_limit_notice']]
    if self.class.support_draft?(content, notices: notices.grep(String))
      add('support_draft_provided', 'message_content', offer_message_id: offer&.message_id,
          user_message_id: offer && @trigger.id, reason: offer&.reason)
    end
  end

  def matched_offer(consent)
    return unless @trigger && consent.is_a?(Hash) && consent['kind'] == 'reply_to_offer'
    return unless consent['offerMessageId'].is_a?(Integer) && consent['offerMessageId'].between?(1, @trigger.id - 1)
    return unless consent['quote'].is_a?(String) && consent['quote'].present? && @trigger.content.to_s.include?(consent['quote'])

    BotBusinessEvent.joins(:message).where(account_id: @conversation.account_id, conversation_id: @conversation.id,
                                         kind: 'support_draft_offered', message_id: consent['offerMessageId'])
                    .where.not(messages: { status: :failed }).first
  end

  def add(kind, source, offer_message_id: nil, user_message_id: nil, reason: nil)
    @events << { account_id: @conversation.account_id, conversation_id: @conversation.id, message_id: @message.id,
                 kind: kind, source: source, occurred_at: @message.created_at, offer_message_id: offer_message_id,
                 user_message_id: user_message_id, reason: reason }
  end
end
