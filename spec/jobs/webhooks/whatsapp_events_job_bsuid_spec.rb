require 'rails_helper'

describe Webhooks::WhatsappEventsJob do
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:inbox) { channel.inbox }
  let(:phone) { '6591234567' }
  let(:bsuid) { 'SG.12345abcde' }
  let(:parent_bsuid) { 'SG.ENT.12345abcde' }

  def receive(id, phone: nil, user_id: nil, parent_user_id: nil)
    contact = { wa_id: phone, user_id: user_id, parent_user_id: parent_user_id,
                profile: { name: 'Test Sender', username: 'test_sender' } }.compact
    message = { id: id, from: phone, from_user_id: user_id, from_parent_user_id: parent_user_id,
                type: 'text', text: { body: 'Hello' } }.compact
    process_event(contacts: [contact], messages: [message])
    inbox.messages.find_by(source_id: id)
  end

  def process_event(**value)
    metadata = { display_phone_number: channel.phone_number.delete_prefix('+'), phone_number_id: channel.provider_config.fetch('phone_number_id') }
    payload = { object: 'whatsapp_business_account', entry: [{ changes: [{ value: value.merge(metadata: metadata) }] }] }
    Webhooks::WhatsappEventsJob.new.perform(payload.with_indifferent_access)
  end

  it 'keeps a Meta number change out of customer conversations and media processing' do
    media = stub_request(:get, channel.media_url(nil)).to_return(status: 400, body: '{}')
    system_message = {
      id: 'wamid.number-change', type: 'system', from: phone,
      system: { type: 'user_changed_number', wa_id: '6581234567', user_id: bsuid, previous_user_id: 'SG.old123' }
    }

    expect { process_event(messages: [system_message]) }.not_to(change { inbox.contact_inboxes.count })
    expect(inbox.conversations).to be_empty
    expect(inbox.messages).to be_empty
    expect(media).not_to have_been_requested
  end

  it 'keeps a BSUID rotation out of an existing conversation' do
    incoming = receive('wamid.initial', user_id: bsuid)
    system_message = {
      id: 'wamid.bsuid-change', type: 'system',
      system: { type: 'user_changed_user_id', user_id: 'SG.new123', previous_user_id: bsuid }
    }

    expect { process_event(messages: [system_message]) }.not_to(change { inbox.messages.count })
    expect(inbox.conversations).to contain_exactly(incoming.conversation)
    expect(inbox.contact_inboxes.pluck(:source_id)).to contain_exactly(bsuid)
  end

  it 'receives a message without a phone number and sends a reply using the BSUID' do
    incoming = receive('wamid.inbound', user_id: bsuid)
    conversation = incoming.conversation

    expect(conversation.contact_inbox.source_id).to eq(bsuid)
    expect(conversation.contact.phone_number).to be_nil
    expect(conversation.contact.additional_attributes['social_whatsapp_user_name']).to eq('test_sender')
    expect { receive('wamid.inbound', user_id: bsuid) }.not_to(change { inbox.messages.incoming.count })

    outgoing = conversation.messages.create!(account: inbox.account, inbox: inbox, message_type: :outgoing, content: 'Reply')
    stub_request(:post, 'https://graph.facebook.com/v13.0/123456789/messages').with do |request|
      body = JSON.parse(request.body)
      body['recipient'] == bsuid && body['recipient_type'] == 'individual' && !body.key?('to')
    end.to_return(status: 200, body: { messages: [{ id: 'wamid.reply' }] }.to_json, headers: { 'Content-Type' => 'application/json' })

    Whatsapp::SendOnWhatsappService.new(message: outgoing).perform
    expect(outgoing.reload.source_id).to eq('wamid.reply')
  end

  it 'keeps a phone-backed conversation when Meta sends that number and a BSUID' do
    original = receive('wamid.phone', phone: phone).conversation
    mixed = receive('wamid.mixed', phone: phone, user_id: bsuid, parent_user_id: parent_bsuid).conversation

    expect(mixed).to eq(original)
    expect(mixed.contact_inbox.source_id).to eq(phone)
    expect(inbox.contact_inboxes.where(contact: original.contact).pluck(:source_id)).to contain_exactly(phone, bsuid, parent_bsuid)
  end

  it 'keeps an existing BSUID conversation when Meta later shares the phone number' do
    original = receive('wamid.bsuid', user_id: bsuid).conversation
    mixed = receive('wamid.mixed', phone: phone, user_id: bsuid).conversation

    expect(mixed).to eq(original)
    expect(mixed.contact_inbox.source_id).to eq(bsuid)
    expect(mixed.contact.phone_number).to eq("+#{phone}")
  end

  it 'uses the parent BSUID for a new sender when it is the only identifier' do
    incoming = receive('wamid.parent', parent_user_id: parent_bsuid)

    expect(incoming.conversation.contact_inbox.source_id).to eq(parent_bsuid)
    expect(incoming.sender.phone_number).to be_nil
  end

  it 'learns a BSUID from an outbound receipt without creating a conversation' do
    conversation = receive('wamid.phone', phone: phone).conversation
    conversation.messages.create!(account: inbox.account, inbox: inbox, message_type: :outgoing, content: 'Reply', source_id: 'wamid.reply')

    expect do
      process_event(statuses: [{ id: 'wamid.reply', status: 'delivered', recipient_id: phone, recipient_user_id: bsuid }])
    end.not_to(change { inbox.conversations.count })

    expect(inbox.contact_inboxes.find_by!(source_id: bsuid).contact).to eq(conversation.contact)
  end
end
