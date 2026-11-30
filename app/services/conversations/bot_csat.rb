# All transitions run under the conversation lock, including incoming message insertion.
class Conversations::BotCsat
  RATING = /\A([1-5])(?:(?:\s*[,;:]\s*|\s+-\s+|\s+)(\S.*))?\z/m
  MAX_FEEDBACK_LENGTH = 1000
  CLOSE_REASONS = %w[command user_requested user_confirmed turn_limit].freeze

  def initialize(conversation)
    @conversation = conversation
  end

  # An old Bot can omit the trigger. The already-persisted authenticated closing
  # message then provides it, so a mixed-version rollout has the same behavior.
  def finish_from_bot(bot, trigger_id)
    return unless enabled?

    @conversation.with_lock do
      next :resolved if @conversation.resolved?
      next :cancelled unless bot_active?(bot) && current_closing_reply?(bot, trigger_id)

      finish(bot)
    end
  end

  def finish(bot)
    return :awaiting_rating if @conversation.bot_csat_deadline_at
    return resolve if @conversation.bot_csat_message_id || @conversation.csat_survey_response || !@conversation.can_reply?

    message = send_prompt(bot, :question)
    Conversations::BotIdleState.new(@conversation).clear
    @conversation.update!(bot_csat_message_id: message.id, bot_csat_deadline_at: deadline)
    :awaiting_rating
  end

  def enabled?
    account = ENV.fetch('OCA_BOT_ACCOUNT_ID', '')
    ids = ENV.fetch('OCA_BOT_CSAT_INBOX_IDS', '').split(',').map(&:strip)
    inbox = @conversation.inbox
    account == @conversation.account_id.to_s && ids.include?(inbox.id.to_s) && (inbox.whatsapp? || inbox.web_widget?)
  end

  def on_message(message, human_response:)
    return if message.private? || !@conversation.bot_csat_deadline_at

    if message.incoming?
      accept_reply(message)
    elsif human_response
      clear
    end
  end

  def expire
    @conversation.with_lock do
      next unless @conversation.bot_csat_deadline_at && @conversation.bot_csat_deadline_at <= Time.current

      prompt = rating_prompt
      prompt && bot_active?(prompt.sender) ? resolve : clear
    end
  end

  private

  def accept_reply(message)
    prompt = rating_prompt
    return clear unless waiting_for_response?(prompt)

    content = message.content.to_s.strip
    return clear unless valid_feedback?(message, content)

    response = prompt.csat_survey_response
    return record_feedback(message, response, content) if response

    match = RATING.match(content)
    match ? record_rating(message, prompt, match[1].to_i, match[2]&.strip.presence) : clear
  end

  def waiting_for_response?(prompt)
    prompt && !prompt.failed? && bot_active?(prompt.sender) && @conversation.bot_csat_deadline_at.future?
  end

  def valid_feedback?(message, content)
    message.sender == @conversation.contact && message.attachments.empty? &&
      content.length.between?(1, MAX_FEEDBACK_LENGTH) && !content.casecmp?('End Conversation')
  end

  def rating_prompt
    @conversation.messages.find_by(id: @conversation.bot_csat_message_id, sender_type: 'AgentBot')
  end

  def current_closing_reply?(bot, trigger_id)
    latest_input = @conversation.messages.incoming.where(private: false).maximum(:id)
    return false unless latest_input && (trigger_id.nil? || trigger_id.to_s == latest_input.to_s)

    # A repeated call can arrive after the rating prompt has already been committed.
    messages = @conversation.messages.where(private: false, message_type: [:incoming, :outgoing])
    reply = messages.where.not(id: @conversation.bot_csat_message_id).reorder(id: :desc).first
    authorized_closing_reply?(reply, bot, latest_input)
  end

  def authorized_closing_reply?(reply, bot, latest_input)
    return false unless reply&.outgoing? && !reply.failed? && reply.sender == bot

    attrs = reply.content_attributes
    attrs['bot_outcome_authorized'] == true && attrs['bot_trigger_message_id'] == latest_input &&
      CLOSE_REASONS.include?(attrs['bot_close_reason'])
  end

  def bot_active?(bot)
    binding = @conversation.inbox.agent_bot_inbox
    @conversation.pending? && @conversation.custom_attributes['ai_paused'] != true &&
      !@conversation.muted? && binding&.active? && binding.agent_bot_id == bot&.id
  end

  def record_rating(message, prompt, rating, feedback)
    CsatSurveys::ResponseBuilder.new(message: prompt).save_response(rating, feedback)
    consume(message)
    return resolve if rating > 2 || feedback.present? || !@conversation.can_reply?

    send_prompt(prompt.sender, :low_rating)
    @conversation.update!(bot_csat_deadline_at: deadline)
  end

  def record_feedback(message, response, content)
    response.update!(feedback_message: content)
    consume(message)
    resolve
  end

  def consume(message)
    message.update!(content_attributes: message.content_attributes.merge('bot_csat' => 'response'))
  end

  def send_prompt(bot, kind)
    @conversation.messages.create!(
      account_id: @conversation.account_id, inbox_id: @conversation.inbox_id, sender: bot,
      message_type: :outgoing, content: I18n.t("conversations.bot_csat.#{kind}", locale: :en),
      content_attributes: { bot_csat: kind.to_s }
    )
  end

  def deadline
    minutes = Integer(ENV.fetch('OCA_BOT_CSAT_WAIT_MINUTES', '5'), exception: false)
    Time.current + (minutes&.between?(1, 1440) ? minutes : 5).minutes
  end

  def clear
    @conversation.update!(bot_csat_deadline_at: nil)
  end

  def resolve
    @conversation.update!(bot_csat_deadline_at: nil, status: :resolved)
    :resolved
  end
end
