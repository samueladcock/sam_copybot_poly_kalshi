# Event Start Time Display & Management Plan

## Overview
Add comprehensive event start time visibility and management to Active Admin for PolymarketTrades. This includes displaying start times, time until event, order expiry times, and filtering/sorting capabilities.

---

## 1. Index Page Enhancements

### Add New Column: "Event Timing"
Display between "Market" and "Amount" columns:

**Content to show:**
- **Game start time** (if available)
- **Time until event** (e.g., "in 2 hours" or "started 30m ago")
- **Order expiry warning** (if < 10 min to event)
- **Missing start time indicator** (for sports markets)

**Visual indicators:**
- 🟢 Green: Event > 1 hour away
- 🟡 Yellow: Event in 10min - 1 hour (order expiry approaching)
- 🔴 Red: Event started or < 10min (order expiry passed)
- ⚪ Gray: No start time (non-timed event or missing data)

### Updated Filters
Add filters for:
- `game_start_time` presence (has/missing)
- `category` (NFL, NBA, Soccer, etc.)
- Time range (events starting today, this week, etc.)

---

## 2. Show Page Enhancements

### New Panel: "Event & Order Timing"
Add before or after "Trading Details" panel:

**Display:**
- Event start time (formatted nicely)
- Countdown/elapsed time
- Calculated order expiry (start time - 10 minutes)
- Time until order expires
- Market close time (end_date_iso)
- Category (NFL, NBA, etc.)

**Actions:**
- "Refresh Start Time" button - manually re-fetch from API
- "Calculate Expiry" button - recalculate default expiry time

---

## 3. Model Methods (PolymarketTrade)

### Add Helper Methods:

```ruby
# Check if market is a timed event
def timed_event?
  game_start_time.present?
end

# Check if market is sports
def sports_market?
  ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'].include?(category)
end

# Calculate default order expiry (10 min before start)
def default_expiry_time
  return nil unless game_start_time
  game_start_time - 10.minutes
end

# Check if order expiry has passed
def expiry_passed?
  return false unless default_expiry_time
  Time.current > default_expiry_time
end

# Time until event starts (in words)
def time_until_event
  return nil unless game_start_time
  if game_start_time > Time.current
    "in #{distance_of_time_in_words(Time.current, game_start_time)}"
  else
    "started #{distance_of_time_in_words(game_start_time, Time.current)} ago"
  end
end

# Timing status for UI
def timing_status
  return :no_time unless timed_event?
  return :expired if expiry_passed?
  
  time_left = game_start_time - Time.current
  if time_left < 10.minutes
    :critical
  elsif time_left < 1.hour
    :warning
  else
    :ok
  end
end
```

---

## 4. Active Admin Changes

### File: `app/admin/polymarket_trades.rb`

**Add Scopes:**
```ruby
scope :timed_events, -> { where.not(game_start_time: nil) }
scope :missing_start_time, -> { 
  where(game_start_time: nil)
    .where(category: ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'])
}
scope :upcoming_events, -> { 
  where('game_start_time > ?', Time.current)
    .order(game_start_time: :asc)
}
scope :expired_orders, -> {
  where('game_start_time IS NOT NULL')
    .where('game_start_time - interval \'10 minutes\' < ?', Time.current)
}
```

**Add Filters:**
```ruby
filter :game_start_time
filter :category, as: :select, collection: proc { 
  PolymarketTrade.distinct.pluck(:category).compact.sort 
}
filter :has_start_time, as: :select, collection: [
  ['Has Start Time', 'yes'],
  ['Missing Start Time', 'no']
]
```

**Add Index Column (after Market column):**
```ruby
column "Event Timing", sortable: :game_start_time do |trade|
  if trade.game_start_time
    status_class = case trade.timing_status
      when :ok then 'ok'
      when :warning then 'warning'
      when :critical then 'error'
      when :expired then 'no'
    end
    
    content = content_tag(:div, style: 'text-align: left;') do
      time_tag = status_tag(trade.time_until_event, class: status_class)
      start_time = content_tag(:div, 
        l(trade.game_start_time, format: :short), 
        style: 'font-size: 0.85em; color: #666; margin-top: 3px;'
      )
      time_tag + start_time
    end
    raw(content)
  elsif trade.sports_market?
    status_tag 'Missing Start Time', class: 'warning'
  else
    content_tag(:span, 'Non-timed', style: 'color: #999; font-size: 0.85em;')
  end
end
```

**Add Panel to Show Page:**
```ruby
panel "⏰ Event & Order Timing", priority: 2 do
  attributes_table_for resource do
    row "Category" do |trade|
      status_tag trade.category if trade.category
    end
    
    row "Event Start Time" do |trade|
      if trade.game_start_time
        div do
          strong_tag = content_tag(:strong, l(trade.game_start_time, format: :long))
          countdown = content_tag(:div, trade.time_until_event, 
            style: 'margin-top: 5px; color: #666;')
          strong_tag + countdown
        end
      else
        status_tag 'Not Available', class: 'warning'
      end
    end
    
    row "Order Expiry (Default)" do |trade|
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
              "expires #{distance_of_time_in_words_to_now(trade.default_expiry_time)} from now",
              style: 'margin-top: 5px; color: #666;'
            )
            time + countdown
          end
        end
      else
        status_tag 'N/A', class: 'default'
      end
    end
    
    row "Market Close Time" do |trade|
      if trade.end_date_iso
        l(Time.parse(trade.end_date_iso), format: :long)
      else
        'Not set'
      end
    end
  end
  
  div style: 'margin-top: 15px;' do
    if !resource.game_start_time && resource.sports_market?
      button_to 'Fetch Start Time', 
        fetch_start_time_admin_polymarket_trade_path(resource),
        method: :post,
        class: 'button',
        data: { confirm: 'Attempt to fetch event start time from Polymarket API?' }
    end
  end
end
```

**Add Member Action:**
```ruby
member_action :fetch_start_time, method: :post do
  enricher = PolymarketEnricher.new(debug: true)
  
  if resource.slug || resource.condition_id
    market_data = enricher.send(:fetch_full_market_data, resource.slug, resource.condition_id)
    
    if market_data && market_data[:game_start_time]
      resource.update(
        game_start_time: market_data[:game_start_time],
        end_date_iso: market_data[:end_date_iso],
        category: market_data[:category]
      )
      redirect_to admin_polymarket_trade_path(resource), 
        notice: "Start time updated: #{market_data[:game_start_time]}"
    else
      redirect_to admin_polymarket_trade_path(resource), 
        alert: "Could not fetch start time from API"
    end
  else
    redirect_to admin_polymarket_trade_path(resource), 
      alert: "Missing slug or condition_id"
  end
end
```

---

## 5. Batch Actions

Add batch actions for bulk operations:

```ruby
batch_action :fetch_start_times, 
  if: proc { authorized?(:update, PolymarketTrade) } do |ids|
  
  trades = PolymarketTrade.find(ids)
  enricher = PolymarketEnricher.new(debug: false)
  
  updated = 0
  trades.each do |trade|
    next unless trade.slug || trade.condition_id
    
    market_data = enricher.send(:fetch_full_market_data, trade.slug, trade.condition_id)
    if market_data && market_data[:game_start_time]
      trade.update(
        game_start_time: market_data[:game_start_time],
        end_date_iso: market_data[:end_date_iso],
        category: market_data[:category]
      )
      updated += 1
    end
  end
  
  redirect_to collection_path, 
    notice: "Updated start times for #{updated} of #{trades.count} trades"
end
```

---

## 6. Rake Task for Backfilling

**File: `lib/tasks/start_times.rake`**

```ruby
namespace :polymarket do
  desc "Backfill missing start times for sports markets"
  task backfill_start_times: :environment do
    trades = PolymarketTrade
      .where(game_start_time: nil)
      .where(category: ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'])
    
    puts "Found #{trades.count} trades missing start times"
    enricher = PolymarketEnricher.new(debug: false)
    
    updated = 0
    trades.find_each do |trade|
      next unless trade.slug || trade.condition_id
      
      market_data = enricher.send(:fetch_full_market_data, trade.slug, trade.condition_id)
      if market_data && market_data[:game_start_time]
        trade.update(
          game_start_time: market_data[:game_start_time],
          end_date_iso: market_data[:end_date_iso],
          category: market_data[:category]
        )
        updated += 1
        print "."
      end
    end
    
    puts "\nUpdated #{updated} trades"
  end
  
  desc "Show start time statistics"
  task start_time_stats: :environment do
    total = PolymarketTrade.count
    with_time = PolymarketTrade.where.not(game_start_time: nil).count
    sports = PolymarketTrade.where(category: ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing']).count
    sports_missing = PolymarketTrade
      .where(game_start_time: nil)
      .where(category: ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'])
      .count
    
    puts "\n=== Event Start Time Statistics ==="
    puts "Total trades: #{total}"
    puts "With start time: #{with_time} (#{(with_time.to_f / total * 100).round(1)}%)"
    puts "Sports markets: #{sports}"
    puts "Sports missing start time: #{sports_missing}"
  end
end
```

---

## Implementation Order

1. Add model methods to `PolymarketTrade`
2. Update Active Admin index with Event Timing column
3. Add scopes and filters
4. Add show page panel
5. Add member action for manual refresh
6. Add batch actions
7. Create rake task
8. Test with existing data

---

## Testing

```ruby
# Test model methods
trade = PolymarketTrade.first
trade.timed_event?
trade.sports_market?
trade.default_expiry_time
trade.time_until_event
trade.timing_status

# Run backfill
rails polymarket:start_time_stats
rails polymarket:backfill_start_times

# Check admin UI
# Visit /admin/polymarket_trades
# Filter by "Missing Start Time"
# Use batch action to fetch start times
```

