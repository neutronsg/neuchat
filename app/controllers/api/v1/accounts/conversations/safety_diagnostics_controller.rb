class Api::V1::Accounts::Conversations::SafetyDiagnosticsController < Api::V1::Accounts::Conversations::BaseController
  before_action :check_admin_authorization?

  def show
    return head :not_found unless enabled?

    ids = requested_ids
    return head :bad_request unless ids

    visible = @conversation.messages.incoming.where(private: false, id: ids).pluck(:id)
    return render json: { diagnostics: [] } if visible.empty?

    render json: BotSafetyClient.fetch(Current.account.id, '/internal/safety/message-diagnostics',
                                       conversation: @conversation.display_id, message_ids: visible.join(','))
  rescue IOError, SystemCallError, SocketError, Net::OpenTimeout, Net::ReadTimeout, JSON::ParserError
    render json: { error: 'safety_unavailable' }, status: :service_unavailable
  end

  private

  def enabled?
    ENV['OCA_BOT_REPORTS_ENABLED'] == 'true' && BotSafetyClient.enabled?(Current.account.id)
  end

  def requested_ids
    value = params[:message_ids]
    return unless value.is_a?(String) && value.bytesize.between?(1, 1700)

    ids = value.split(',', -1)
    ids if ids.size <= 100 && ids.all? { |id| id.match?(/\A[1-9]\d{0,15}\z/) && id.to_i <= 9_007_199_254_740_991 }
  end
end
