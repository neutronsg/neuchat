# https://docs.360dialog.com/whatsapp-api/whatsapp-api/media
# https://developers.facebook.com/docs/whatsapp/api/media/

class Whatsapp::IncomingMessageWhatsappCloudService < Whatsapp::IncomingMessageBaseService
  private

  def processed_params
    @processed_params ||= params[:entry].try(:first).try(:[], 'changes').try(:first).try(:[], 'value')
  end

  def unprocessable_message_type?(type)
    # Keep Meta identity-change notifications outside the customer message pipeline.
    type == 'system' || super
  end

  def with_sender_lock(&)
    incoming_identity.with_lock(&)
  end

  def set_contact
    @contact_inbox = incoming_identity.resolve(incoming_contact_attributes)
    @contact = @contact_inbox&.contact
  end

  def incoming_identity
    @incoming_identity ||= Whatsapp::CloudContactIdentity.new(
      inbox: inbox,
      phone_source_id: sender_phone && processed_waid(sender_phone),
      user_ids: [sender_profile[:parent_user_id].presence || sender_message[:from_parent_user_id],
                 sender_profile[:user_id].presence || sender_message[:from_user_id]]
    )
  end

  def incoming_contact_attributes
    profile = sender_profile[:profile] || {}
    phone = "+#{sender_phone}" if sender_phone
    { name: profile[:name].presence || phone || profile[:username].presence, phone_number: phone, username: profile[:username] }
  end

  def sender_phone
    @sender_phone ||= [sender_profile[:wa_id], sender_message[:from]].find { |value| value.to_s.match?(/\A[1-9][0-9]{1,14}\z/) }
  end

  def sender_profile
    @processed_params[:contacts]&.first || {}
  end

  def sender_message
    @processed_params[:messages].first
  end

  def update_message_with_status(message, status)
    super
    user_ids = status.values_at(:recipient_user_id, :recipient_parent_user_id).compact_blank
    return if user_ids.empty? || !message.outgoing? || message.inbox_id != inbox.id

    contact_inbox = message.conversation.contact_inbox
    return unless contact_inbox

    identity = Whatsapp::CloudContactIdentity.new(inbox: inbox, user_ids: user_ids)
    identity.with_lock { identity.sync_aliases(contact_inbox.contact) }
  end

  def download_attachment_file(attachment_payload)
    url_response = HTTParty.get(inbox.channel.media_url(attachment_payload[:id]), headers: inbox.channel.api_headers)
    # This url response will be failure if the access token has expired.
    inbox.channel.authorization_error! if url_response.unauthorized?
    Down.download(url_response.parsed_response['url'], headers: inbox.channel.api_headers) if url_response.success?
  end
end
