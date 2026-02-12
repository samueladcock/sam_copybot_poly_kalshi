module Polymarket
  class Market
    include GammaClient
    include ClobClient
    attr_reader :client

    def initialize(debug: false)
      @debug = debug
    end
    
    def find_market_by_token_id(token_id)
      # Extract book summary
      book_summary = unauthenticated_clob_get(path: "/book", query: { token_id: token_id })
      return {error: true, message: "Failed to extract book summary"} unless book_summary

      # https://gamma-api.polymarket.com/markets?clob_token_ids=7691589925046235056792425405378185913653565766444813682380185082657516563334
      market_data = gamma_get(path: "/markets", query: { clob_token_ids: token_id })
      return {error: true, message: "Failed to extract market data"} unless market_data

      market_data
      {
        market_data: market_data,
        book_summary: book_summary
      }
    end

  end
end