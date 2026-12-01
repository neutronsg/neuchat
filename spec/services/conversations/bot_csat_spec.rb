require 'rails_helper'

RSpec.describe Conversations::BotCsat, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:account) { create(:account) }
  let(:channel) { create(:channel_widget, account: account) }
  let(:inbox) do
    create(:inbox, account: account, channel: channel, csat_survey_enabled: false,
                   csat_config: { mode: 'in_chat', in_chat_enabled: true, wait_minutes: 2 })
  end
  let(:bot) { create(:agent_bot, account: account, bot_config: { idle_auto_resolve_enabled: true, idle_auto_resolve_after: 10 }) }
  let(:binding) { create(:agent_bot_inbox, inbox: inbox, agent_bot: bot) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, status: :pending) }

  before do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('OCA_BOT_ACCOUNT_ID', '').and_return(account.id.to_s)
    binding
  end

  def incoming(text)
    create(:message, account: account, inbox: inbox, conversation: conversation,
                     sender: conversation.contact, content: text, message_type: :incoming)
  end

  def outgoing(attrs)
    create(:message, account: account, inbox: inbox, conversation: conversation,
                     sender: bot, message_type: :outgoing, content_attributes: attrs)
  end

  def start_rating(reason = 'command')
    trigger = incoming('End Conversation')
    outgoing(bot_outcome_authorized: true, bot_trigger_message_id: trigger.id, bot_close_reason: reason)
    expect(described_class.new(conversation).finish_from_bot(bot, trigger.id)).to eq(:awaiting_rating)
    trigger
  end

  def prompts
    prompt_kinds = %w[question low_rating]
    conversation.messages.reload.select { |message| prompt_kinds.include?(message.content_attributes['bot_csat']) }
  end

  it 'starts CSAT through the authenticated closing API and exports the stored feedback' do
    trigger = incoming('End Conversation')
    base = "/api/v1/accounts/#{account.id}/conversations/#{conversation.display_id}"
    token = { api_access_token: bot.access_token.token }
    attributes = { bot_outcome_protocol: 1, bot_trigger_message_id: trigger.id, bot_close_reason: 'command' }
    post "#{base}/messages", params: { content: 'Thank you.', content_attributes: attributes }, headers: token, as: :json
    expect(response).to have_http_status(:success)
    post "#{base}/toggle_status", params: { status: 'resolved', bot_trigger_message_id: trigger.id }, headers: token, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body['payload']).to include('current_status' => 'pending', 'bot_close_result' => 'awaiting_rating')

    incoming('4, Clear & helpful')
    admin = create(:user, account: account, role: :administrator)
    get "/api/v1/accounts/#{account.id}/csat_survey_responses",
        headers: admin.create_new_auth_token, as: :json
    expect(response.parsed_body.first).to include('rating' => 4, 'feedback_message' => 'Clear & helpful')
    get "/api/v1/accounts/#{account.id}/csat_survey_responses/download",
        params: { since: 1.day.ago.to_i, until: 1.day.from_now.to_i }, headers: admin.create_new_auth_token
    expect(response).to have_http_status(:success)
    expect(CSV.parse(response.body)[1]).to include('4', 'Clear & helpful')
    get "/api/v1/accounts/#{account.id}/csat_survey_responses/metrics",
        headers: admin.create_new_auth_token, as: :json
    expect(response.parsed_body).to include('total_count' => 1, 'total_sent_messages_count' => 1)
  end

  it 'asks once across repeated closing calls and stores rating and inline feedback in the native response' do
    trigger = start_rating
    expect(described_class.new(conversation).finish_from_bot(bot, trigger.id)).to eq(:awaiting_rating)
    expect(prompts.count).to eq(1)
    rating = incoming('2, the answer was not helpful')
    expect(rating.reload).to have_attributes(conversation_id: conversation.id, content_attributes: include('bot_csat' => 'response'))
    expect(conversation.reload).to be_resolved
    expect(conversation.csat_survey_response).to have_attributes(rating: 2, feedback_message: 'the answer was not helpful')
    expect(prompts.count).to eq(1)
    expect(conversation.label_list).to be_empty
  end

  it 'asks once for a low score comment and records it on the existing response' do
    start_rating('turn_limit')
    travel 1.minute
    incoming('1')
    expect(conversation.reload).to be_pending
    expect(conversation.csat_survey_response.rating).to eq(1)
    expect(prompts.count).to eq(2)
    travel 61.seconds
    Conversations::BotCsatResolutionJob.perform_now
    expect(conversation.reload).to be_pending
    incoming('The instructions were unclear.')
    expect(conversation.reload).to be_resolved
    expect(conversation.csat_survey_response.feedback_message).to eq('The instructions were unclear.')
  end

  it 'expires without a score and preserves a low score when its comment expires' do
    start_rating('user_requested')
    travel 3.minutes
    Conversations::BotCsatResolutionJob.perform_now
    expect(conversation.reload).to be_resolved
    expect(conversation.csat_survey_response).to be_nil

    fresh = create(:conversation, account: account, inbox: inbox, status: :pending)
    described_class.new(fresh).finish(bot)
    create(:message, account: account, inbox: inbox, conversation: fresh, sender: fresh.contact, content: '2', message_type: :incoming)
    travel 3.minutes
    Conversations::BotCsatResolutionJob.perform_now
    expect(fresh.reload).to be_resolved
    expect(fresh.csat_survey_response).to have_attributes(rating: 2, feedback_message: nil)
  end

  it 'passes a new question through and never asks again in the same conversation' do
    start_rating('user_confirmed')
    message = incoming('How can I download the app?')
    expect(message.reload.content_attributes).not_to have_key('bot_csat')
    expect(conversation.reload.bot_csat_deadline_at).to be_nil
    expect(conversation).to be_pending
    expect(conversation.csat_survey_response).to be_nil
    outgoing(bot_outcome_authorized: true, bot_trigger_message_id: message.id, bot_close_reason: 'turn_limit')
    expect(described_class.new(conversation).finish_from_bot(bot, message.id)).to eq(:resolved)
    expect(prompts.count).to eq(1)
  end

  it 'does not claim a rating when a new message won the lock before close' do
    trigger = incoming('End Conversation')
    outgoing(bot_outcome_authorized: true, bot_trigger_message_id: trigger.id, bot_close_reason: 'command')
    incoming('I have another question')
    expect(described_class.new(conversation).finish_from_bot(bot, trigger.id)).to eq(:cancelled)
    expect(conversation.reload).to be_pending
    expect(prompts.count).to eq(0)
  end

  it 'uses the inbox question and accepts a reply to an outstanding prompt after disabling CSAT' do
    inbox.update!(csat_config: inbox.csat_config.merge('in_chat_question' => 'Please rate this chat from 1 to 5.'))
    start_rating
    expect(prompts.first.content).to eq('Please rate this chat from 1 to 5.')

    inbox.update!(csat_config: inbox.csat_config.merge('in_chat_enabled' => false))
    expect(described_class.new(conversation.reload)).not_to be_enabled

    incoming('5')
    expect(conversation.reload).to be_resolved
    expect(conversation.csat_survey_response.rating).to eq(5)
  end

  it 'honours human takeover and does not retain a pending deadline' do
    start_rating
    conversation.update!(status: :open)
    expect(incoming('5').reload.content_attributes).not_to have_key('bot_csat')
    expect(conversation.reload).to be_open
    expect(conversation.bot_csat_deadline_at).to be_nil
  end

  context 'with a WhatsApp inbox' do
    let(:channel) { create(:channel_whatsapp, account: account, sync_templates: false, validate_provider_config: false) }

    it 'starts a rating at the idle deadline and suppresses the link after resolving' do
      inbox.update!(csat_survey_enabled: true)
      trigger = incoming('Can you help?')
      outgoing(bot_idle_authorized: true, bot_idle_protocol: 1, bot_awaiting_user: true,
               bot_idle_notice: 'This conversation has ended.', bot_trigger_message_id: trigger.id)

      travel 11.minutes
      Conversations::BotIdleResolutionJob.perform_now
      expect(conversation.reload).to be_pending
      expect(prompts.count).to eq(1)
      conversation.contact.update!(phone_number: '+12025550109')
      conversation.contact_inbox.update!(source_id: '12025550109')
      params = { contacts: [{ wa_id: '12025550109', profile: { name: 'Local CSAT test' } }],
                 messages: [{ id: 'local-rating-5', from: '12025550109', type: 'text', text: { body: '5' } }] }
      Whatsapp::IncomingMessageService.new(inbox: inbox, params: params.with_indifferent_access).perform
      expect(conversation.messages.find_by!(source_id: 'local-rating-5').content_attributes).to include('bot_csat' => 'response')
      expect(conversation.reload).to be_resolved
      expect(conversation.csat_survey_response.rating).to eq(5)
      expect(CsatSurveyService.new(conversation: conversation).perform).to be_nil
      expect(conversation.messages.where(content_type: :input_csat)).to be_empty
    end
  end
end
