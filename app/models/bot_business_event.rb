class BotBusinessEvent < ApplicationRecord
  KINDS = %w[reply_observed company_admin_guidance hr_admin_guidance support_email_provided support_draft_offered
             support_draft_accepted support_draft_provided].freeze
  SOURCES = %w[bot_decision message_content message_record].freeze

  belongs_to :account
  belongs_to :conversation
  belongs_to :message

  validates :kind, inclusion: { in: KINDS }
  validates :source, inclusion: { in: SOURCES }
end
