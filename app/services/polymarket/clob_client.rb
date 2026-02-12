module Polymarket::ClobClient
  CLOB_API_URL = "https://clob.polymarket.com"

  def unauthenticated_clob_get(path:, query: {})
    response = HTTParty.get("#{CLOB_API_URL}#{path}", query: query)
    response.parsed_response
  end
end