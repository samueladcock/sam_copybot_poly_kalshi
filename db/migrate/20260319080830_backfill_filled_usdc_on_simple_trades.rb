class BackfillFilledUsdcOnSimpleTrades < ActiveRecord::Migration[7.1]
  def up
    SimpleTrade.where.not(status: [:pending, :skipped]).where(filled_usdc: nil).find_each do |trade|
      resp = trade.last_response
      next unless resp.is_a?(Hash)

      # Kalshi responses may be nested under an 'order' key
      kalshi_data = resp['order'].is_a?(Hash) ? resp['order'] : resp

      filled_size = nil
      filled_usdc = nil

      # Kalshi response (fill_count_fp format)
      if kalshi_data['fill_count_fp'].present?
        filled_size = kalshi_data['fill_count_fp'].to_f
        taker_cost = kalshi_data['taker_fill_cost_dollars'].to_f
        maker_cost = kalshi_data['maker_fill_cost_dollars'].to_f
        filled_usdc = [taker_cost, maker_cost].max

      # Polymarket get_order response (size_matched format)
      elsif resp['size_matched'].present?
        filled_size = resp['size_matched'].to_f
        price = resp['price']&.to_f || trade.price.to_f
        filled_usdc = filled_size * price if filled_size > 0 && price > 0

      # Polymarket POST /order response (makingAmount/takingAmount format)
      elsif resp['transactionsHashes'].present? || resp['takingAmount'].present?
        filled_size = resp['takingAmount'].to_f
        filled_usdc = resp['makingAmount'].to_f
      end

      next unless filled_size && filled_size > 0

      attrs = {}
      attrs[:filled_size] = filled_size if trade.filled_size.nil? || trade.filled_size == 0
      attrs[:filled_usdc] = filled_usdc.round(6) if filled_usdc && filled_usdc > 0
      trade.update_columns(attrs) if attrs.any?
    end
  end

  def down
    # No-op: data backfill only
  end
end
