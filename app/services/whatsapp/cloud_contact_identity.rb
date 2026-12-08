# Resolves the identifiers supplied together by Meta for a WhatsApp Cloud sender.
# Each alias is scoped to the inbox and belongs to the same contact.
class Whatsapp::CloudContactIdentity
  pattr_initialize [:inbox!, :phone_source_id, :user_ids!]

  def with_lock(&)
    keys = source_ids.sort.map { |id| "sender:#{inbox.id}:#{id}" }
    lock_sources(keys, &)
  end

  def resolve(contact_attributes)
    return if source_ids.empty?

    contact_inboxes = inbox.contact_inboxes.where(source_id: source_ids).index_by(&:source_id)
    preferred = preferred_source_id(contact_inboxes)
    contact_inbox = contact_inboxes[preferred]
    unless contact_inbox
      existing = source_ids.filter_map { |id| contact_inboxes[id] }.first
      contact_inbox = if existing
                        create_alias(existing.contact, preferred)
                      else
                        ContactInboxWithContactBuilder.new(inbox: inbox, source_id: preferred, contact_attributes: contact_attributes).perform
                      end
    end

    sync_aliases(contact_inbox.contact)
    update_contact(contact_inbox.contact, contact_attributes)
    contact_inbox
  end

  def sync_aliases(contact)
    existing_ids = inbox.contact_inboxes.where(source_id: source_ids).pluck(:source_id)
    (source_ids - existing_ids).each { |id| create_alias(contact, id) }
  end

  private

  def source_ids
    @source_ids ||= [phone_source_id, *user_ids.grep(RegexHelper::WHATSAPP_BSUID_REGEX)].compact.uniq
  end

  def preferred_source_id(contact_inboxes)
    return source_ids.first if source_ids.one? || phone_source_id.blank?

    # Preserve phone history for mixed payloads, or existing BSUID history when a phone is first shared.
    source_ids.find { |id| contact_inboxes[id]&.conversations&.exists? } || phone_source_id
  end

  def create_alias(contact, source_id)
    # A savepoint lets the unique index settle concurrent inserts without aborting the caller's transaction.
    ContactInbox.transaction(requires_new: true) do
      inbox.contact_inboxes.create!(contact: contact, source_id: source_id)
    end
  rescue ActiveRecord::RecordNotUnique
    inbox.contact_inboxes.find_by!(source_id: source_id)
  end

  def update_contact(contact, attributes)
    phone = attributes[:phone_number]
    username = attributes[:username].to_s.delete_prefix('@').presence
    phone_changed = phone.present? && contact.phone_number.blank?
    username_changed = username.present? && contact.additional_attributes['social_whatsapp_user_name'] != username
    return unless phone_changed || username_changed

    contact.with_lock do
      updates = { phone_number: unclaimed_phone(contact, phone), additional_attributes: username_attributes(contact, username) }.compact
      contact.update!(updates) if updates.present?
    end
  end

  def unclaimed_phone(contact, phone)
    return unless phone.present? && contact.phone_number.blank?
    return unless inbox.contact_inboxes.exists?(source_id: phone_source_id, contact: contact)
    return if contact.account.contacts.exists?(phone_number: phone)

    phone
  end

  def username_attributes(contact, username)
    attributes = contact.additional_attributes
    return if username.blank? || attributes['social_whatsapp_user_name'] == username

    profile = (attributes['social_profiles'] || {}).merge('whatsapp' => username)
    attributes.merge('social_profiles' => profile, 'social_whatsapp_user_name' => username)
  end

  # Acquire overlapping aliases in the same order before selecting or creating a conversation.
  def lock_sources(keys, &)
    return yield if keys.empty?

    Whatsapp::ProcessingLock.synchronize(keys.first) { lock_sources(keys.drop(1), &) }
  end
end
