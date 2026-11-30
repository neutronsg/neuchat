require 'rails_helper'

RSpec.describe Conversations::BotBusinessActivity do
  let(:account) { create(:account) }
  let(:inbox) { create(:inbox, account: account) }
  let(:bot) { create(:agent_bot, account: account) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, status: :pending) }
  let(:email) { 'oca.support@changiairport.com' }
  let(:draft) { "To: #{email}\n\n**Subject:** Account help\n\nHello OCA Support,\n\nPlease help with my account." }

  before { create(:agent_bot_inbox, inbox: inbox, agent_bot: bot) }

  def incoming(content = 'Account help')
    create(:message, conversation: conversation, account: account, inbox: inbox, sender: conversation.contact, content: content, message_type: :incoming)
  end

  def reply(content, trigger: incoming, advice: [], offer: nil, stage: 'none', activity: true, notices: {}, **attributes)
    escalation = if stage == 'none'
                   { stage: stage, reason: 'none', destination: 'none', consentMessageId: 0 }
                 else
                   { stage: stage, reason: 'requires_other_person', destination: 'oca_support', consentMessageId: stage == 'accepted' ? trigger.id : 0 }
                 end
    metadata = { version: 1, contactAdvice: advice }
    metadata[:supportDraftConsent] = { kind: 'reply_to_offer', quote: trigger.content, offerMessageId: offer.id } if offer
    create(:message, conversation: conversation, account: account, inbox: inbox, sender: bot, content: content, message_type: :outgoing,
                     content_attributes: { bot_outcome_protocol: 1, bot_outcome_authorized: true, bot_trigger_message_id: trigger&.id,
                                           bot_business_activity: activity ? metadata : nil,
                                           bot_outcome: { escalation: escalation, categories: [], enquiries: [] }, **notices }, **attributes)
  end

  def events(message)
    BotBusinessEvent.where(message_id: message.id)
  end

  def report(metric = 'events_v1')
    V2::Reports::BotOutcomesBuilder.new(account, from: 1.day.ago.to_i, to: 1.day.from_now.to_i, escalation_metric: metric)
  end

  it 'records the canonical email once both alone and in the draft, without counting either as an escalation' do
    address = reply("Email [#{email.upcase}](mailto:#{email}).")
    unsolicited_draft = reply(draft)
    expect(events(address).pluck(:kind)).to contain_exactly('reply_observed', 'support_email_provided')
    expect(events(unsolicited_draft).pluck(:kind)).to contain_exactly('reply_observed', 'support_email_provided', 'support_draft_provided')
    expect(report.build[:escalation_rate]).to eq(0)
    expect(report('legacy').build[:escalation_rate]).to eq(0)
  end

  it 'observes an authenticated public address even when there is no trigger or it was processed previously' do
    trigger = incoming
    reply('How can I help?', trigger: trigger)
    expect(events(reply(email, trigger: trigger)).pluck(:kind)).to include('support_email_provided')
    expect(events(reply(email, trigger: nil)).pluck(:kind)).to include('support_email_provided')
  end

  it 'records guidance for both routes independently without counting an escalation' do
    guidance = reply('Contact your company administrator. HR can help find them if needed.', advice: %w[company_admin hr company_admin])
    expect(events(guidance).pluck(:kind)).to contain_exactly('reply_observed', 'company_admin_guidance', 'hr_admin_guidance')
    expect(report.build[:detail_total]).to eq(0)
  end

  it 'binds the complete offer, consent and draft, then counts the conversation once in both metrics and exports' do
    offer = reply('Would you like an OCA Support draft?', stage: 'offered')
    consent = incoming('Yes, please.')
    sent = reply(draft, trigger: consent, offer: offer, stage: 'accepted')
    expect(events(offer).pluck(:kind)).to include('support_draft_offered')
    expect(events(sent).where(kind: 'support_draft_accepted').pick(:user_message_id, :offer_message_id)).to eq([consent.id, offer.id])
    expect(events(sent).where(kind: 'support_draft_provided').pick(:user_message_id, :offer_message_id)).to eq([consent.id, offer.id])
    replayed_consent = incoming('Yes, please.')
    reply(draft, trigger: replayed_consent, offer: offer, stage: 'accepted')
    [report, report('legacy')].each do |builder|
      summary = builder.build
      expect(summary.values_at(:escalation_rate, :detail_total)).to eq([100.0, 1])
      expect(summary[:details].first[:destination]).to eq('oca_support')
      expect(CSV.parse(builder.csv, headers: true)[0]['destination']).to eq('oca_support')
    end
    described_class.new(conversation).record(sent, consent)
    expect(events(sent).where(kind: 'support_email_provided').count).to eq(1)
  end

  it 'retains consent as an event even if the Bot only provides the address' do
    offer = reply('Would you like an OCA Support draft?', stage: 'offered')
    sent = reply("Email #{email}.", trigger: incoming('Yes, please.'), offer: offer)
    expect(events(sent).pluck(:kind)).to contain_exactly('reply_observed', 'support_draft_accepted', 'support_email_provided')
    expect(report.build[:escalation_rate]).to eq(0)
  end

  it 'does not interpret a notice appended to email headings as a draft body' do
    offer = reply('Would you like an OCA Support draft?', stage: 'offered')
    disclosure = 'This response is generated by AI.'
    limit = "We have reached the limit. Contact #{email}."
    sent = reply("Subject: Account help\n\nHello OCA Support,\n\n#{limit}\n\n<#{disclosure}>",
                 trigger: incoming('Yes, please.'), offer: offer, notices: { bot_ai_disclosure: disclosure, bot_limit_notice: limit })
    expect(events(sent).pluck(:kind)).to contain_exactly('reply_observed', 'support_email_provided', 'support_draft_accepted')
    expect(report.build[:escalation_rate]).to eq(0)
  end

  it 'ignores an offer from another conversation even when the metadata quotes the current user' do
    foreign = create(:conversation, account: account, inbox: inbox)
    source = create(:message, conversation: foreign, account: account, inbox: inbox, sender: bot, message_type: :outgoing)
    BotBusinessEvent.create!(account: account, conversation: foreign, message: source, kind: 'support_draft_offered',
                             source: 'bot_decision', occurred_at: source.created_at)
    sent = reply(draft, trigger: incoming('Yes, please.'), offer: source)
    expect(events(sent).where(kind: 'support_draft_accepted')).to be_empty
    expect(report.build[:escalation_rate]).to eq(0)
  end

  it 'excludes failed replies and invalidates event-based escalation when an offer or draft later fails' do
    offer = reply('Would you like an OCA Support draft?', stage: 'offered')
    sent = reply(draft, trigger: incoming('Yes, please.'), offer: offer, stage: 'accepted')
    expect(report.build[:detail_total]).to eq(1)
    sent.update!(status: :failed)
    expect(report.build[:detail_total]).to eq(0)
    expect(report('legacy').build[:detail_total]).to eq(1)
    sent.update!(status: :sent)
    offer.update!(status: :failed)
    expect(report.build[:detail_total]).to eq(0)
    expect(events(reply(email, status: :failed))).to be_empty
  end

  it 'preserves the default historical metric and does not guess an event chain for legacy accepted records' do
    sent = reply(draft, trigger: incoming('Yes, please.'), stage: 'accepted', activity: false)
    expect(events(sent).pluck(:kind)).to eq(['support_email_provided'])
    expect(report('legacy').build[:escalation_rate]).to eq(100.0)
    expect(report.build.values_at(:escalation_rate, :event_tracked_conversation_count)).to eq([0.0, 0])
  end

  it 'excludes private replies, user text and similar-looking addresses' do
    expect(events(incoming(email))).to be_empty
    expect(events(reply(email, private: true))).to be_empty
    variants = reply("other-#{email} and #{email}.example")
    expect(events(variants).pluck(:kind)).to eq(['reply_observed'])
  end

  it 'records the configured support address by matching the outgoing content' do
    expect(described_class.support_email?('Please email **HELP@EXAMPLE.COM**.', 'help@example.com')).to be(true)
    expect(described_class.support_email?('Please email help@example.com.evil.', 'help@example.com')).to be(false)
  end
end
