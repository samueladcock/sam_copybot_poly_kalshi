# Automatic Retry Enrichment Implementation Plan

## Problem

Polymarket API takes 5-60 seconds to index new markets after blockchain transactions. When webhooks arrive immediately, enrichment fails because the market data isn't available yet. Currently requires manual retry.

## Solution

Implement automatic retry system using delayed_job with exponential backoff.

---

## Changes Required

### 1. Add Retry Tracking to Database

**Migration: `db/migrate/XXXXXX_add_retry_fields_to_api_request_logs.rb`**

Add fields to track retry attempts:

- `enrichment_attempts` (integer, default: 0) - Count how many times we've tried
- `next_retry_at` (datetime, nullable) - When to retry next
- `enrichment_error` (text, nullable) - Last error message
```ruby
class AddRetryFieldsToApiRequestLogs < ActiveRecord::Migration[7.0]
  def change
    add_column :api_request_logs, :enrichment_attempts, :integer, default: 0
    add_column :api_request_logs, :next_retry_at, :datetime
    add_column :api_request_logs, :enrichment_error, :text
    
    add_index :api_request_logs, :next_retry_at
  end
end
```


### 2. Create Retry Job

**File: `app/jobs/retry_enrichment_job.rb` (NEW)**

Background job to retry failed enrichments:

```ruby
class RetryEnrichmentJob < ApplicationJob
  queue_as :default
  
  # Retry schedule: 10s, 30s, 1min, 5min, 10min
  RETRY_DELAYS = [10.seconds, 30.seconds, 1.minute, 5.minutes, 10.minutes].freeze
  MAX_ATTEMPTS = 5
  
  def perform(api_request_log_id, attempt = 1)
    log = ApiRequestLog.find_by(id: api_request_log_id)
    return unless log
    
    # Skip if already has a trade
    return if log.polymarket_trades.any?
    
    Rails.logger.info("Retry enrichment attempt #{attempt}/#{MAX_ATTEMPTS} for ApiRequestLog ##{log.id}")
    
    # Update attempt counter
    log.update(enrichment_attempts: attempt)
    
    # Try to enrich
    enricher = PolymarketEnricher.new(debug: attempt == MAX_ATTEMPTS) # Debug on last attempt
    result = enricher.enrich_and_save(log, force_update: true)
    
    if result
      # SUCCESS!
      Rails.logger.info("✓ Successfully enriched ApiRequestLog ##{log.id} on attempt #{attempt}")
      log.update(
        next_retry_at: nil,
        enrichment_error: nil
      )
    elsif attempt < MAX_ATTEMPTS
      # Schedule next retry
      next_delay = RETRY_DELAYS[attempt]
      next_retry_time = next_delay.from_now
      
      log.update(
        next_retry_at: next_retry_time,
        enrichment_error: "Market not indexed yet (attempt #{attempt})"
      )
      
      RetryEnrichmentJob.set(wait: next_delay).perform_later(log.id, attempt + 1)
      
      Rails.logger.info("→ Scheduled retry #{attempt + 1}/#{MAX_ATTEMPTS} for ApiRequestLog ##{log.id} at #{next_retry_time}")
    else
      # MAX ATTEMPTS REACHED
      Rails.logger.warn("✗ Failed to enrich ApiRequestLog ##{log.id} after #{MAX_ATTEMPTS} attempts")
      log.update(
        next_retry_at: nil,
        enrichment_error: "Failed after #{MAX_ATTEMPTS} attempts - market may not exist in Polymarket API"
      )
    end
  end
end
```

### 3. Update ApiRequestLog Model

**File: `app/models/api_request_log.rb`**

Modify the callback to trigger retry on failure:

```ruby
# Add scope for retry queue
scope :pending_retry, -> {
  where("next_retry_at IS NOT NULL AND next_retry_at <= ?", Time.current)
}

scope :failed_enrichment, -> {
  polymarket_transactions
    .left_joins(:polymarket_trades)
    .where(polymarket_trades: { id: nil })
    .where("enrichment_attempts >= ?", 5)
}

private

def enrich_polymarket_transaction
  ::EnrichmentLog.log_enrichment(self) do
    enricher = ::PolymarketEnricher.new(debug: false)
    result = enricher.enrich_and_save(self, force_update: true)
    
    # If enrichment failed (returned nil), schedule retry
    if result.nil?
      Rails.logger.info("Initial enrichment failed for ApiRequestLog ##{id}, scheduling retry in 10s")
      
      self.update(
        enrichment_attempts: 1,
        next_retry_at: 10.seconds.from_now,
        enrichment_error: "Initial enrichment failed - market not indexed yet"
      )
      
      # Schedule first retry
      RetryEnrichmentJob.set(wait: 10.seconds).perform_later(id, 1)
    else
      # SUCCESS on first attempt
      Rails.logger.info("✓ Successfully enriched ApiRequestLog ##{id} on first attempt")
      self.update(
        enrichment_attempts: 1,
        next_retry_at: nil,
        enrichment_error: nil
      )
    end
    
    result
  end
rescue => e
  Rails.logger.error("Failed to enrich Polymarket transaction for ApiRequestLog ##{id}: #{e.message}")
  self.update(
    enrichment_error: e.message,
    enrichment_attempts: (enrichment_attempts || 0) + 1
  )
end
```

### 4. Add Rake Task for Manual Retry

**File: `lib/tasks/enrichment.rake` (NEW)**

Useful for retrying stuck logs or catching up after downtime:

```ruby
namespace :enrichment do
  desc "Retry all pending enrichments"
  task retry_pending: :environment do
    logs = ApiRequestLog.pending_retry
    puts "Found #{logs.count} logs pending retry"
    
    logs.find_each do |log|
      attempt = log.enrichment_attempts || 1
      RetryEnrichmentJob.perform_later(log.id, attempt)
      puts "Queued retry for ApiRequestLog ##{log.id} (attempt #{attempt})"
    end
    
    puts "Done!"
  end
  
  desc "Retry all unenriched Polymarket transactions"
  task retry_unenriched: :environment do
    logs = ApiRequestLog.unenriched_polymarket.where("enrichment_attempts < ?", 5)
    puts "Found #{logs.count} unenriched logs"
    
    logs.find_each do |log|
      attempt = (log.enrichment_attempts || 0) + 1
      RetryEnrichmentJob.perform_later(log.id, attempt)
      puts "Queued retry for ApiRequestLog ##{log.id} (attempt #{attempt})"
    end
    
    puts "Done!"
  end
  
  desc "Show enrichment stats"
  task stats: :environment do
    total_polymarket = ApiRequestLog.polymarket_transactions.count
    enriched = ApiRequestLog.polymarket_transactions.joins(:polymarket_trades).count
    pending_retry = ApiRequestLog.pending_retry.count
    failed = ApiRequestLog.failed_enrichment.count
    unenriched = total_polymarket - enriched - pending_retry - failed
    
    puts "\n=== Enrichment Statistics ==="
    puts "Total Polymarket transactions: #{total_polymarket}"
    puts "Successfully enriched: #{enriched} (#{(enriched.to_f / total_polymarket * 100).round(1)}%)"
    puts "Pending retry: #{pending_retry}"
    puts "Failed (max attempts): #{failed}"
    puts "Unenriched (not started): #{unenriched}"
  end
end
```

### 5. Update Admin UI (Optional)

**File: `app/admin/api_request_logs.rb`**

Add enrichment status to admin:

```ruby
index do
  selectable_column
  id_column
  column :created_at
  column "Status" do |log|
    if log.polymarket_trades.any?
      status_tag "Enriched", :ok
    elsif log.next_retry_at
      status_tag "Retry Scheduled", :warning
    elsif log.enrichment_attempts.to_i >= 5
      status_tag "Failed", :error
    else
      status_tag "Pending", :default
    end
  end
  column :enrichment_attempts
  column :next_retry_at
  column :enrichment_error, ->(log) { truncate(log.enrichment_error, length: 50) }
  actions
end

show do
  attributes_table do
    row :id
    row :created_at
    row :enrichment_attempts
    row :next_retry_at
    row :enrichment_error
    row "Trades" do |log|
      log.polymarket_trades.count
    end
  end
  
  panel "Retry Enrichment" do
    button_to "Retry Now", retry_admin_api_request_log_path(resource), 
      method: :post, 
      data: { confirm: "Retry enrichment for this log?" }
  end
end

member_action :retry, method: :post do
  attempt = (resource.enrichment_attempts || 0) + 1
  RetryEnrichmentJob.perform_later(resource.id, attempt)
  redirect_to admin_api_request_log_path(resource), notice: "Enrichment retry queued"
end
```

---

## Deployment Steps

1. **Run migration**
   ```bash
   rails db:migrate
   ```

2. **Ensure delayed_job is running**
   ```bash
   bin/delayed_job status
   # If not running:
   bin/delayed_job start
   ```

3. **Monitor logs**
   ```bash
   tail -f log/delayed_job.log
   ```

4. **Check stats**
   ```bash
   rails enrichment:stats
   ```

5. **Manually retry stuck items** (if needed)
   ```bash
   rails enrichment:retry_unenriched
   ```


---

## Benefits

- ✅ **No manual intervention** - trades automatically retry until enriched
- ✅ **Fast initial response** - webhook acknowledged immediately
- ✅ **Eventually consistent** - all trades get enriched once API indexes them
- ✅ **Smart backoff** - exponential delays prevent API hammering
- ✅ **Max attempts limit** - won't retry forever on genuinely missing markets
- ✅ **Visibility** - clear tracking of retry status and attempts
- ✅ **Recoverable** - can manually retry or catch up after downtime

---

## Testing Plan

1. **Test immediate success**: Trade that's already indexed
2. **Test delayed success**: New trade that needs 1-2 retries
3. **Test max attempts**: Trade that will never succeed (bad token ID)
4. **Test recovery**: Stop delayed_job, restart, verify retries continue
5. **Load test**: Process 50+ webhooks simultaneously

---

## Monitoring

Key metrics to watch:

- Average attempts before success (should be 1-2)
- Percentage enriched on first attempt (target: >50%)
- Number hitting max attempts (should be very low)
- Delayed job queue depth (should stay near 0)