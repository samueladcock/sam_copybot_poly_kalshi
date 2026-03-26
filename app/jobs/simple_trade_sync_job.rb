class SimpleTradeSyncJob < ApplicationJob
  queue_as :default

  def perform(lookback_hours: 1, settle_after_hours: 48, settle_batch_size: 500)
    ENV['LOOKBACK_HOURS'] = lookback_hours.to_s
    ENV['SETTLE_AFTER_HOURS'] = settle_after_hours.to_s
    ENV['SETTLE_BATCH_SIZE'] = settle_batch_size.to_s

    require 'rake'
    Rails.application.load_tasks unless Rake::Task.task_defined?('simple_trades:sync')
    Rake::Task['simple_trades:sync'].reenable
    Rake::Task['simple_trades:sync'].invoke
  end
end
