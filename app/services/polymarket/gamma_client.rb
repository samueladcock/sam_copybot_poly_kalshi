module Polymarket::GammaClient

  GAMMA_API_URL = "https://gamma-api.polymarket.com"

  def gamma_get(path:, query: {})
    response = HTTParty.get("#{GAMMA_API_URL}#{path}", query: query)
    response.parsed_response
  end
end