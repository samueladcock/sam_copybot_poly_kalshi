Sentry.init do |config|
  config.dsn = 'https://cc39ab6348b92b06602e401fd24848ed@o4508070468845568.ingest.us.sentry.io/4510957192675328'
  config.breadcrumbs_logger = [:active_support_logger, :http_logger]
  config.traces_sample_rate = 0.1
  config.enabled_environments = %w[production staging]
end
