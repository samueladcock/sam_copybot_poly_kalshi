ActiveAdmin.register EnrichmentLog do
  menu false
  # menu label: -> { inline_svg_tag('heroicons/clipboard-document-list-outline.svg',class:"w-4 h-4 mr-1") + 'Enrichment Logs' }
  
  # Read-only resource
  actions :all, except: [:new, :create, :edit, :update, :destroy]

  # Scopes for filtering
  scope :all, default: true
  scope :successful, -> { successful }
  scope :failed_attempts, -> { failed_attempts }
  scope :skipped_attempts, -> { skipped_attempts }
  scope :recent, -> { recent.limit(100) }

  # Filters
  filter :status, as: :select, collection: EnrichmentLog.statuses
  filter :result_type, as: :select
  filter :admin_user, as: :select, collection: -> { AdminUser.all }
  # filter :api_request_log
  # filter :polymarket_trade
  filter :started_at
  filter :completed_at
  filter :duration_seconds
  filter :created_at

  # Index page
  index do
    selectable_column
    id_column
    column :status do |log|
      status_tag log.status, class: case log.status
        when 'success' then 'yes'
        when 'failed' then 'error'
        when 'skipped' then 'warning'
        else 'no'
      end
    end
    column :result_type do |log|
      case log.result_type
      when 'trade_created'
        status_tag 'Trade Created', class: 'yes'
      when 'already_exists'
        status_tag 'Already Exists', class: 'warning'
      when 'no_polymarket_activity'
        status_tag 'No Activity', class: 'no'
      when 'no_trade_data'
        status_tag 'No Data', class: 'no'
      when 'error'
        status_tag 'Error', class: 'error'
      else
        log.result_type
      end
    end
    column "Summary" do |log|
      content_tag(:div, style: 'max-width: 400px;') do
        log.reason || 'N/A'
      end
    end
    column :api_request_log do |log|
      link_to "Log ##{log.api_request_log_id}", admin_api_request_log_path(log.api_request_log)
    end
    column :polymarket_trade do |log|
      if log.polymarket_trade
        link_to "Trade ##{log.polymarket_trade_id}", admin_polymarket_trade_path(log.polymarket_trade)
      else
        '-'
      end
    end
    column :duration_seconds do |log|
      "#{log.duration_seconds&.round(3)}s" if log.duration_seconds
    end
    column :started_at do |log|
      time_ago_in_words(log.started_at) + ' ago' if log.started_at
    end
    actions
  end

  # Show page
  show do
    attributes_table do
      row :id
      row :status do |log|
        status_tag log.status, class: case log.status
          when 'success' then 'yes'
          when 'failed' then 'error'
          when 'skipped' then 'warning'
          else 'no'
        end
      end
      row :result_type do |log|
        status_tag log.result_type
      end
      row :reason do |log|
        content_tag(:div, style: 'padding: 10px; background: #f5f5f5; border-radius: 4px;') do
          log.reason
        end
      end
    end
    
    panel "Timing" do
      attributes_table_for resource do
        row :started_at
        row :completed_at
        row :duration_seconds do |log|
          "#{log.duration_seconds} seconds" if log.duration_seconds
        end
        row :created_at
        row :updated_at
      end
    end
    
    panel "Associated Records" do
      attributes_table_for resource do
        row :api_request_log do |log|
          link_to "ApiRequestLog ##{log.api_request_log_id}", admin_api_request_log_path(log.api_request_log)
        end
        row :polymarket_trade do |log|
          if log.polymarket_trade
            link_to "PolymarketTrade ##{log.polymarket_trade_id}", admin_polymarket_trade_path(log.polymarket_trade)
          else
            content_tag(:em, 'No trade created')
          end
        end
      end
    end
    
    if resource.error_message.present?
      panel "Error Details", style: 'background: #fee; border-color: #f88;' do
        pre style: 'color: #c00; white-space: pre-wrap;' do
          resource.error_message
        end
      end
    end
    
    if resource.extracted_data.present?
      panel "Extracted Trade Data" do
        pre do
          JSON.pretty_generate(resource.extracted_data)
        end
      end
    end
    
    if resource.raw_enrichment_data.present?
      panel "Raw Enrichment Data" do
        pre do
          JSON.pretty_generate(resource.raw_enrichment_data)
        end
      end
    end
  end
  
  # CSV export
  csv do
    column :id
    column :status
    column :result_type
    column :reason
    column :api_request_log_id
    column :polymarket_trade_id
    column :duration_seconds
    column :started_at
    column :completed_at
    column :created_at
  end

  controller do
    def scoped_collection
      if current_admin_user.superadmin?
        super
      else
        super.where(admin_user_id: current_admin_user.id)
      end
    end
  end
end

