# Complete Polymarket Trade Enrichment Refactor

## Overview

Comprehensive refactor to properly extract event timing data, improve maker/taker detection, and persist all raw API responses for audit/debugging purposes.

---

## Issues Addressed

### 1. Missing Event Start Times

- Current: `game_start_time` often null for sports markets
- Problem: Can't calculate order expiry (needs to be 10 min before event)
- Solution: Extract timing from `events[]` array in market response

### 2. Incorrect Data Extraction

- Current: Looking for `gameStartTime` at market level
- Problem: Timing is in the `events[]` array, matched by `event_slug`
- Solution: Navigate market → events[] → find by event_slug → extract startTime

### 3. Maker/Taker Detection Unreliable

- Current: Using blockchain transaction heuristics
- Problem: Can't definitively determine from blockchain alone
- Solution: Document limitations, improve heuristics, consider API enhancement

### 4. Raw Data Loss

- Current: Only storing minimal processed data
- Problem: Can't debug or re-process when API structure changes
- Solution: Store complete raw responses for market and event data

---

## API Structure Understanding

### Market Response Structure

```
GET /markets/slug/{slug}
Response:
{
  "id": "632899",
  "question": "Will Arsenal vs. Crystal Palace end in a draw?",  ← Market question
  "slug": "epl-ars-cry-2025-10-26-draw",                        ← Market slug
  "conditionId": "0xadf4e84...",
  "gameStartTime": "2025-10-26 14:00:00+00",                    ← Sometimes here
  "events": [                                                    ← Event data array
    {
      "slug": "epl-ars-cry-2025-10-26",                         ← Event slug (match this!)
      "title": "Arsenal vs. Crystal Palace",                     ← Event title
      "startTime": "2025-10-26T14:00:00Z",                      ← Event start time ✓
      "endDate": "2025-10-26T14:00:00Z",                        ← Event end time
      "gameId": "90091078"                                       ← Game ID
    }
  ]
}
```

### Trade Data We Have

```ruby
{
  market_title: "Will Arsenal vs. Crystal Palace end in a draw?",  # Keep
  slug: "epl-ars-cry-2025-10-26-draw",                            # Market slug
  event_slug: "epl-ars-cry-2025-10-26",                           # Event slug - use to match!
  outcome: "Yes"                                                   # Keep
}
```

### What We Need To Add

```ruby
{
  # NEW - Event level data
  event_title: "Arsenal vs. Crystal Palace",
  event_start_time: "2025-10-26T14:00:00Z",  # From event.startTime
  event_end_time: "2025-10-26T14:00:00Z",    # From event.endDate
  game_id: "90091078",                        # From event.gameId
  
  # NEW - Single raw_json column stores EVERYTHING
  raw_json: {
    trade: { ... },      # Original trade data from API
    market: { ... },     # Full market response
    event: { ... }       # Matched event from events[]
  }
}
```

---

## Implementation Plan

### Phase 1: Database Schema Updates

**Migration: Add Event Fields**

```ruby
class AddEventFieldsToPolymarketTrades < ActiveRecord::Migration[7.0]
  def change
    # Event-level information
    add_column :polymarket_trades, :event_title, :string
    add_column :polymarket_trades, :event_start_time, :datetime
    add_column :polymarket_trades, :event_end_time, :datetime
    add_column :polymarket_trades, :game_id, :string
    
    # Single raw JSON column for ALL API responses (trade, market, events)
    add_column :polymarket_trades, :raw_json, :jsonb
    
    # Indexes
    add_index :polymarket_trades, :event_start_time
    add_index :polymarket_trades, :game_id
    add_index :polymarket_trades, :raw_json, using: :gin
  end
end
```

### Phase 2: Update PolymarketClient

**File: `app/services/polymarket_client.rb`**

Add method to fetch market with events:

```ruby
def market_with_events(slug)
  log_debug("Fetching market with events for slug: #{slug}")
  
  result = market_by_slug(slug)
  return nil unless result
  
  # Handle array response
  market = result.is_a?(Array) ? result.first : result
  
  log_debug("Market has #{(market['events'] || []).count} events")
  
  market
end
```

### Phase 3: Update PolymarketEnricher

**File: `app/services/polymarket_enricher.rb`**

#### New Method: Extract Event Data

```ruby
def extract_event_data(market_response, event_slug)
  return nil unless market_response && event_slug.present?
  
  events = market_response["events"] || []
  
  log_debug("Looking for event with slug: #{event_slug} in #{events.count} events")
  
  # Find matching event
  event = events.find { |e| e["slug"] == event_slug }
  
  if event
    log_debug("✓ Found matching event: #{event['title']}")
    {
      event_title: event["title"],
      event_start_time: event["startTime"] || event["start_date"],
      event_end_time: event["endDate"] || event["end_date"],
      game_id: event["gameId"],
      event_slug: event["slug"],
      raw_event_data: event  # Store complete event data
    }
  else
    log_debug("⚠️  No matching event found for slug: #{event_slug}")
    nil
  end
end
```

#### Update: fetch_full_market_data

```ruby
def fetch_full_market_data(slug, condition_id = nil)
  return nil unless slug || condition_id
  
  log_debug("Fetching full market data for slug: #{slug || 'N/A'}")
  
  # Fetch market with events
  market = if slug
    result = @client.market_with_events(slug)
    if result.is_a?(Array)
      log_debug("Result is array with #{result.count} elements, taking first")
      result = result.first
    end
    result
  elsif condition_id
    # Try to get by condition_id first, then fetch by slug if found
    result = @client.market_by_condition_id(condition_id)
    if result && result["slug"]
      @client.market_with_events(result["slug"])
    else
      result
    end
  end
  
  return nil unless market
  
  # Validate we got the essential data
  market_title = market["question"] || market["title"]
  unless market_title.present?
    log_debug("⚠️  CRITICAL: Market data missing title/question")
    return nil
  end
  
  outcome = extract_outcome_for_token(market, condition_id)
  unless outcome.present?
    log_debug("⚠️  CRITICAL: Cannot extract outcome from market data")
    return nil
  end
  
  log_debug("✓ Full market data retrieved: #{market_title}")
  
  {
    market: market_title,
    outcome: outcome,
    slug: market["market_slug"] || market["slug"],
    icon: market["icon"] || market["image"],
    outcome_index: extract_outcome_index_for_token(market, condition_id),
    event_slug: market["event_slug"] || market["eventSlug"],
    game_start_time: parse_game_start_time(market),
    end_date_iso: market["end_date_iso"] || market["endDate"] || market["end_date"],
    category: extract_category(market),
    description: market["description"],
    market_response: market  # Pass through for raw_json
  }
rescue => e
  log_debug("Failed to fetch full market data: #{e.message}")
  log_debug("Backtrace: #{e.backtrace.first(3).join(', ')}")
  nil
end
```

#### Update: format_from_api_matches

```ruby
def format_from_api_matches(matches, activities)
  matches.map do |match|
    data = {
      type: match["type"],
      market: match["title"],
      outcome: match["outcome"],
      side: match["side"],
      price: match["price"],
      size: match["size"],
      shares: match["size"],
      amount_usdc: match["usdcSize"],
      timestamp: match["timestamp"],
      transaction_hash: match["transactionHash"],
      user: match["proxyWallet"],
      proxy_wallet: match["proxyWallet"],
      condition_id: match["conditionId"],
      slug: match["slug"],
      event_slug: match["eventSlug"],
      outcome_index: match["outcomeIndex"],
      asset: match["asset"],
      icon: match["icon"],
      maker_or_taker: determine_maker_or_taker(activities, match["proxyWallet"])
    }
    
    # Fetch full market data WITH events
    if match["slug"]
      log_debug("Attempting to fetch market and event data for slug: #{match['slug']}")
      begin
        market_data = fetch_full_market_data(match["slug"], match["conditionId"])
        if market_data
          # Extract event data using event_slug
          event_extracted = nil
          if match["eventSlug"] && market_data[:market_response]
            event_extracted = extract_event_data(
              market_data[:market_response], 
              match["eventSlug"]
            )
            
            if event_extracted
              log_debug("✓ Extracted event data: #{event_extracted[:event_title]}")
              data.merge!(event_extracted.except(:raw_event_data))
            else
              log_debug("⚠️  Could not extract event data")
            end
          end
          
          # Add other market metadata
          data[:game_start_time] = market_data[:game_start_time]
          data[:end_date_iso] = market_data[:end_date_iso]
          data[:category] = market_data[:category]
          data[:description] = market_data[:description]
          
          # Build complete raw_json
          data[:raw_json] = {
            trade: match,                                    # Original trade from API
            market: market_data[:market_response],          # Full market response
            event: event_extracted&.dig(:raw_event_data)   # Matched event
          }
        end
      rescue => e
        log_debug("⚠️  Optional metadata fetch failed: #{e.message}")
      end
    end
    
    data
  end
end
```

### Phase 4: Update PolymarketTrade Model

**File: `app/models/polymarket_trade.rb`**

#### Add Helper Methods

```ruby
# Event timing
def event_has_start_time?
  event_start_time.present?
end

def time_until_event
  return nil unless event_start_time
  if event_start_time > Time.current
    "in #{distance_of_time_in_words(Time.current, event_start_time)}"
  else
    "started #{distance_of_time_in_words(event_start_time, Time.current)} ago"
  end
end

# Order expiry (10 minutes before event start)
def default_expiry_time
  return nil unless event_start_time
  event_start_time - 10.minutes
end

def expiry_passed?
  return false unless default_expiry_time
  Time.current > default_expiry_time
end

def time_until_expiry
  return nil unless default_expiry_time
  return "expired" if expiry_passed?
  "#{distance_of_time_in_words_to_now(default_expiry_time)}"
end

# Status indicators
def timing_status
  return :no_time unless event_has_start_time?
  return :expired if expiry_passed?
  
  time_left = event_start_time - Time.current
  if time_left < 10.minutes
    :critical  # Red - order expiry imminent
  elsif time_left < 1.hour
    :warning   # Yellow - approaching
  else
    :ok        # Green - plenty of time
  end
end

# Check if this is a sports market that should have timing
def sports_market?
  ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'].include?(category)
end

def missing_start_time?
  sports_market? && !event_has_start_time?
end
```

### Phase 5: Active Admin Updates

**File: `app/admin/polymarket_trades.rb`**

#### Add Scopes

```ruby
scope :with_start_time, -> { where.not(event_start_time: nil) }
scope :missing_start_time, -> { 
  where(event_start_time: nil)
    .where(category: ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'])
}
scope :upcoming_events, -> { 
  where('event_start_time > ?', Time.current)
    .order(event_start_time: :asc)
}
scope :orders_expiring_soon, -> {
  where('event_start_time IS NOT NULL')
    .where('event_start_time > ?', Time.current)
    .where('event_start_time < ?', 1.hour.from_now)
}
```

#### Update Index - Add Event Timing Column

```ruby
column "Event Timing", sortable: :event_start_time do |trade|
  if trade.event_has_start_time?
    status_class = case trade.timing_status
      when :ok then 'ok'
      when :warning then 'warning'
      when :critical then 'error'
      when :expired then 'no'
    end
    
    content = content_tag(:div, style: 'text-align: left;') do
      # Event title (if different from market)
      event_line = if trade.event_title && trade.event_title != trade.market_title
        content_tag(:div, trade.event_title, 
          style: 'font-weight: 600; font-size: 0.9em; color: #333; margin-bottom: 3px;')
      else
        ''.html_safe
      end
      
      # Countdown status
      time_tag = status_tag(trade.time_until_event, class: status_class)
      
      # Start time
      start_time = content_tag(:div, 
        l(trade.event_start_time, format: :short), 
        style: 'font-size: 0.85em; color: #666; margin-top: 3px;'
      )
      
      event_line + time_tag + start_time
    end
    raw(content)
  elsif trade.missing_start_time?
    status_tag 'Missing Start Time', class: 'warning'
  else
    content_tag(:span, 'Non-timed', style: 'color: #999; font-size: 0.85em;')
  end
end
```

#### Add Show Panel - Event & Timing

```ruby
panel "⏰ Event & Order Timing" do
  attributes_table_for resource do
    row "Event" do |trade|
      if trade.event_title
        content_tag(:div) do
          title = content_tag(:strong, trade.event_title)
          game_id = if trade.game_id
            content_tag(:div, "Game ID: #{trade.game_id}", 
              style: 'color: #666; font-size: 0.9em; margin-top: 3px;')
          else
            ''.html_safe
          end
          title + game_id
        end
      else
        'N/A'
      end
    end
    
    row "Event Start Time" do |trade|
      if trade.event_start_time
        content_tag(:div) do
          time_display = content_tag(:strong, l(trade.event_start_time, format: :long))
          countdown = content_tag(:div, trade.time_until_event, 
            style: 'margin-top: 5px; color: #666;')
          time_display + countdown
        end
      else
        status_tag 'Not Available', class: 'warning'
      end
    end
    
    row "Order Expiry (10 min before)" do |trade|
      if trade.default_expiry_time
        if trade.expiry_passed?
          content_tag(:div) do
            expired_tag = status_tag 'EXPIRED', class: 'error'
            time = content_tag(:span, 
              " at #{l(trade.default_expiry_time, format: :short)}", 
              style: 'margin-left: 8px;'
            )
            expired_tag + time
          end
        else
          content_tag(:div) do
            time = content_tag(:strong, l(trade.default_expiry_time, format: :short))
            countdown = content_tag(:div, 
              "expires #{trade.time_until_expiry} from now",
              style: 'margin-top: 5px; color: #666;'
            )
            time + countdown
          end
        end
      else
        status_tag 'N/A', class: 'default'
      end
    end
    
    row "Category" do |trade|
      status_tag trade.category if trade.category
    end
    
    row "Market Close" do |trade|
      if trade.end_date_iso
        l(Time.parse(trade.end_date_iso), format: :long)
      else
        'Not set'
      end
    end
  end
  
  # Action buttons
  div style: 'margin-top: 15px;' do
    if !resource.event_start_time && resource.slug
      button_to 'Fetch Event Data', 
        fetch_event_data_admin_polymarket_trade_path(resource),
        method: :post,
        class: 'button',
        data: { confirm: 'Attempt to fetch event timing from Polymarket API?' }
    end
  end
end

# Add Raw Data panel for debugging
panel "🔍 Raw API Data", style: 'margin-top: 20px;' do
  if resource.raw_json.present?
    # Trade data
    if resource.raw_json['trade']
      h4 "Trade Data"
      pre style: 'background: #f5f5f5; padding: 10px; overflow-x: auto; font-size: 0.85em;' do
        JSON.pretty_generate(resource.raw_json['trade'])
      end
    end
    
    # Market response
    if resource.raw_json['market']
      h4 "Market Response", style: 'margin-top: 15px;'
      pre style: 'background: #f5f5f5; padding: 10px; overflow-x: auto; font-size: 0.85em;' do
        JSON.pretty_generate(resource.raw_json['market'])
      end
    end
    
    # Event data
    if resource.raw_json['event']
      h4 "Event Data", style: 'margin-top: 15px;'
      pre style: 'background: #f5f5f5; padding: 10px; overflow-x: auto; font-size: 0.85em;' do
        JSON.pretty_generate(resource.raw_json['event'])
      end
    end
  else
    para "No raw data available", style: 'color: #999;'
  end
end
```

#### Add Member Action

```ruby
member_action :fetch_event_data, method: :post do
  enricher = PolymarketEnricher.new(debug: true)
  
  if resource.slug
    # Fetch market with events
    market = enricher.instance_variable_get(:@client).market_with_events(resource.slug)
    
    if market && resource.event_slug
      # Extract event data
      event_data = enricher.send(:extract_event_data, market, resource.event_slug)
      
      if event_data
        resource.update(
          event_title: event_data[:event_title],
          event_start_time: event_data[:event_start_time],
          event_end_time: event_data[:event_end_time],
          game_id: event_data[:game_id],
          raw_json: {
            trade: resource.raw_json&.dig('trade') || resource.raw_data,
            market: market,
            event: event_data[:raw_event_data]
          }
        )
        redirect_to admin_polymarket_trade_path(resource), 
          notice: "Event data updated: #{event_data[:event_title]} - #{event_data[:event_start_time]}"
      else
        redirect_to admin_polymarket_trade_path(resource), 
          alert: "Could not extract event data - no matching event_slug"
      end
    else
      redirect_to admin_polymarket_trade_path(resource), 
        alert: "Could not fetch market data or missing event_slug"
    end
  else
    redirect_to admin_polymarket_trade_path(resource), 
      alert: "Missing slug"
  end
end
```

---

## Maker/Taker Detection

### Current Status

Using blockchain transaction heuristics:

- Atomic swap (USDC + tokens in same tx) → TAKER
- Multiple contract interactions → TAKER
- Simple transactions → MAKER
- Default → TAKER

### Limitations

1. **Cannot be 100% accurate** from blockchain alone
2. Polymarket Data API doesn't return maker/taker flag in `/trades` response
3. Would need order book history for definitive determination

### Recommended Approach

**Document the limitation:**

```ruby
# NOTE: Maker/Taker determination uses blockchain heuristics and cannot
# be 100% accurate without order book access. Most trades (>80%) are TAKER.
# 
# Heuristics:
# - Atomic swap (USDC + tokens same tx) = TAKER (high confidence)
# - Multiple contract interactions = TAKER (medium confidence)
# - Simple transactions = MAKER (low confidence)
```

### Future Enhancement

If maker/taker is critical, consider:

1. Query Polymarket order book API with order IDs
2. Use Bitquery or blockchain indexer with OrderFilled events
3. Contact Polymarket to add field to Data API

---

## Testing Plan

### 1. Test Event Data Extraction

```ruby
# In Rails console
trade = PolymarketTrade.where.not(event_slug: nil).first
client = PolymarketClient.new(debug: true)
market = client.market_with_events(trade.slug)
enricher = PolymarketEnricher.new(debug: true)
event_data = enricher.send(:extract_event_data, market, trade.event_slug)
pp event_data
```

### 2. Test Timing Methods

```ruby
trade = PolymarketTrade.with_start_time.first
trade.time_until_event
trade.default_expiry_time
trade.timing_status
trade.expiry_passed?
```

### 3. Backfill Existing Trades

```ruby
# Rake task
rails polymarket:backfill_event_data

# Manual in console
PolymarketTrade.missing_start_time.limit(10).each do |trade|
  # Use admin action logic
end
```

---

## Implementation Checklist

- [ ] Create migration for event fields
- [ ] Run migration
- [ ] Update PolymarketClient with market_with_events
- [ ] Update PolymarketEnricher with extract_event_data
- [ ] Update fetch_full_market_data to use events
- [ ] Update format_from_api_matches to extract event data
- [ ] Add helper methods to PolymarketTrade model
- [ ] Update Active Admin index with timing column
- [ ] Add Event & Timing panel to show page
- [ ] Add Raw Data panel for debugging
- [ ] Add fetch_event_data member action
- [ ] Create rake task for backfilling
- [ ] Test with existing trades
- [ ] Document maker/taker limitations
- [ ] Update .cursorrules with event data flow

---

## Success Criteria

✅ Event start times populated for all sports markets

✅ Order expiry correctly calculated (start - 10 min)

✅ UI shows timing with color-coded status

✅ Raw API responses stored for debugging

✅ Can backfill missing event data

✅ Maker/taker limitations documented