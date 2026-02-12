class WebhooksController < ApplicationController
  skip_before_action :verify_authenticity_token
  def alchemy
    raw = request.body.read
    payload = begin
      JSON.parse(raw) rescue {}
    end

    webhook_id = payload["webhookId"] || payload["webhook_id"] || payload.dig("webhook", "id") || params[:webhookId] || params[:webhook_id]

    admin_user = nil
    if webhook_id.present?
      wallet = Wallet.find_by(alchemy_webhook_id: webhook_id)
      admin_user = wallet&.admin_user
    end

    ApiRequestLog.create(
      kind: "alchemy_webhook",
      url: request.url,
      content: payload.presence || raw,
      admin_user: admin_user
    )
    render json: { message: "Webhook received" }, status: :ok
  end
end