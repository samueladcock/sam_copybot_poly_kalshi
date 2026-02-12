class PolymarketOrderPollJob < ApplicationJob
  queue_as :default

  def perform(order_id)
    order = PolymarketOrder.find_by(id: order_id)
    return unless order

    account = order.polymarket_account
    client = account.client

    resp = client.get_order(order.order_id)

    # If direct fetch failed, check if order was filled or cancelled
    if resp.nil?
      begin
        # Grace period: if order was just created, wait before checking (race condition prevention)
        if order.placed_at && order.placed_at > 30.seconds.ago
          Rails.logger.info("Order #{order.order_id} was just placed (#{((Time.current - order.placed_at).round)}s ago), waiting before checking status")
          order.update(last_checked_at: Time.current)
          safe_enqueue(10.seconds, order.id)
          return
        end
        
        # Check if order has transaction hashes, indicating it was filled/matched
        if order.last_response.is_a?(Hash) && order.last_response['transactionsHashes'].present?
          Rails.logger.info("Order #{order.order_id} appears filled (has transaction hashes)")
          making_amount = order.last_response['makingAmount']&.to_f
          taking_amount = order.last_response['takingAmount']&.to_f
          order.update!(
            status: 'FILLED',
            filled_size: taking_amount || order.filled_size || 0,
            avg_fill_price: making_amount && taking_amount ? (making_amount / taking_amount) : order.avg_fill_price,
            last_checked_at: Time.current,
            error: nil
          )
          return
        end
        
        # Check open orders list
        open_orders = client.get_orders(status: 'OPEN') || []
        still_open = open_orders.any? { |o| o['orderID'] == order.order_id || o['orderId'] == order.order_id }
        
        if !still_open && (order.status_open? || order.status_partially_filled?)
          # Check if order has expiration set and if it's still valid
          expiration_time = nil
          if order.payload.is_a?(Hash) && order.payload['order'] && order.payload['order']['expiration']
            expiration_epoch = order.payload['order']['expiration'].to_i
            expiration_time = Time.at(expiration_epoch) if expiration_epoch > 0
          end
          
          # If order has expiration and it hasn't passed, don't mark as cancelled yet
          if expiration_time && Time.current < expiration_time
            seconds_until_expiry = (expiration_time - Time.current).round
            Rails.logger.info("Order #{order.order_id} not in open list but expiration is in #{seconds_until_expiry}s (#{expiration_time}), keeping OPEN status")
            order.update(last_checked_at: Time.current)
            # Re-check closer to expiration or in 30 seconds, whichever is sooner
            wait_time = [seconds_until_expiry - 10, 30].min
            wait_time = [wait_time, 10].max # Minimum 10 seconds
            safe_enqueue(wait_time.seconds, order.id)
            return
          elsif expiration_time && Time.current >= expiration_time
            # Expiration has passed, mark as expired
            Rails.logger.info("Order #{order.order_id} expiration time has passed (#{expiration_time}), marking as EXPIRED")
            order.update!(status: 'EXPIRED', last_checked_at: Time.current, error: "Order expired at #{expiration_time}")
            return
          end
          
          # Order not in open list - check if we have evidence it was filled
          # If last_response shows success and makingAmount/takingAmount, it's likely filled
          if order.last_response.is_a?(Hash) && order.last_response['success'] && 
             (order.last_response['makingAmount'].present? || order.last_response['takingAmount'].present?)
            Rails.logger.info("Order #{order.order_id} likely filled (success with amounts in last_response)")
            order.update!(
              status: 'FILLED',
              filled_size: order.last_response['takingAmount']&.to_f || order.filled_size || 0,
              last_checked_at: Time.current,
              error: nil
            )
          else
            # No evidence of fill, mark as cancelled (only if order has been around for a while and has no expiration)
            if order.placed_at && order.placed_at < 2.minutes.ago && !expiration_time
              order.update!(status: 'CANCELLED', last_checked_at: Time.current, error: 'Marked cancelled (not found in open orders)')
            else
              # Still within grace period, re-check later
              Rails.logger.info("Order #{order.order_id} not found yet, will re-check (placed #{((Time.current - order.placed_at).round)}s ago)")
              order.update(last_checked_at: Time.current)
              safe_enqueue(15.seconds, order.id)
            end
          end
          return
        end
      rescue => e
        order.update(error: "poll error: #{e.message}", last_checked_at: Time.current)
      end
      safe_enqueue(30.seconds, order.id)
      return
    end

    # Normalize status from CLOB to our enum
    raw_status = (resp['status'] || order.status).to_s.downcase
    status_map = {
      'live' => 'OPEN',
      'open' => 'OPEN',
      'partially_filled' => 'PARTIALLY_FILLED',
      'partial' => 'PARTIALLY_FILLED',
      'filled' => 'FILLED',
      'matched' => 'FILLED',
      'cancelled' => 'CANCELLED',
      'canceled' => 'CANCELLED',
      'expired' => 'EXPIRED'
    }
    status = status_map[raw_status] || order.status
    filled = (resp['filledSize'] || resp['filled'] || order.filled_size).to_f
    avg_price = (resp['avgFillPrice'] || order.avg_fill_price).to_f

    # Log if order was cancelled or expired to help debug
    error_field = nil
    if status == 'CANCELLED' || status == 'EXPIRED'
      error_msg = resp['errorMsg'] || resp['error'] || resp['reason'] || 'No error message provided'
      Rails.logger.warn("Order #{order.order_id} #{status.downcase}: #{error_msg}")
      Rails.logger.warn("Order response: #{resp.inspect}")
      error_field = "#{status.downcase}: #{error_msg}"
    end

    order.update!(
      status: status,
      filled_size: filled,
      avg_fill_price: avg_price,
      last_response: resp,
      last_checked_at: Time.current,
      error: error_field
    )

    # Re-enqueue while not in terminal state
    unless order.terminal?
      safe_enqueue(15.seconds, order.id)
    end
  rescue => e
    order.update(error: e.message, last_checked_at: Time.current) if order
  end

  private

  # Safely enqueue the job, handling cases where the delayed_jobs table might not exist
  def safe_enqueue(wait_time, order_id)
    self.class.set(wait: wait_time).perform_later(order_id)
  rescue => e
    # If enqueueing fails (e.g., delayed_jobs table doesn't exist), log the error
    # but don't crash the job execution. The order will be checked on next manual trigger
    # or when the table is created and jobs are re-enqueued.
    Rails.logger.error("Failed to enqueue PolymarketOrderPollJob for order #{order_id}: #{e.message}")
    Rails.logger.error("This usually means the delayed_jobs table doesn't exist. Run: rails db:migrate")
    # Optionally, you could store a flag on the order to retry later
  end
end


