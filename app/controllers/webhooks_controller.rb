class WebhooksController < ApplicationController
  skip_before_action :verify_authenticity_token
  def alchemy
    ApiRequestLog.create(
      kind: "alchemy_webhook",
      url: request.url,
      content: request.body.read
    )
    render json: { message: "Webhook received" }, status: :ok
  end
end