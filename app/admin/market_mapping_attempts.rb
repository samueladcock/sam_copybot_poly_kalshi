ActiveAdmin.register MarketMappingAttempt do
  menu label: -> { inline_svg_tag('heroicons/map-outline.svg', class: 'w-4 h-4 mr-1') + 'Kalshi Mappings' }

  actions :index, :show

  scope :all, default: true
  scope :matched
  scope :unmatched

  filter :matched
  filter :match_method, as: :select, collection: %w[title_match title_match_expanded subtitle_match subtitle_match_expanded team_code_fallback strike_match]
  filter :confidence
  filter :poly_event_slug, label: 'Slug'
  filter :poly_market_title
  filter :kalshi_ticker
  filter :admin_user,
         label: 'Admin User',
         collection: -> { AdminUser.order(:email).pluck(:email, :id) },
         if: proc { current_admin_user.superadmin? }
  filter :created_at

  index do
    id_column
    column :matched do |attempt|
      if attempt.matched?
        status_tag 'MATCHED', class: 'ok'
      else
        status_tag 'NO MATCH', class: 'error'
      end
    end
    column :match_method do |attempt|
      attempt.match_method || '-'
    end
    column :confidence do |attempt|
      if attempt.confidence && attempt.confidence > 0
        number_with_precision(attempt.confidence, precision: 2)
      else
        '-'
      end
    end
    column 'Polymarket', :poly_market_title do |attempt|
      truncate(attempt.poly_market_title || '-', length: 60)
    end
    column 'Slug', :poly_event_slug do |attempt|
      truncate(attempt.poly_event_slug || '-', length: 50)
    end
    column 'Kalshi Ticker', :kalshi_ticker do |attempt|
      attempt.kalshi_ticker || '-'
    end
    column 'Kalshi Title', :kalshi_title do |attempt|
      truncate(attempt.kalshi_title || '-', length: 60)
    end
    column :candidate_count
    column :duration_seconds do |attempt|
      attempt.duration_seconds ? "#{attempt.duration_seconds}s" : '-'
    end
    column :simple_trade do |attempt|
      if attempt.simple_trade_id
        link_to "##{attempt.simple_trade_id}", admin_simple_trade_path(attempt.simple_trade_id)
      else
        '-'
      end
    end
    column :created_at
    actions
  end

  show do
    attributes_table do
      row :id
      row :matched do |attempt|
        if attempt.matched?
          status_tag 'MATCHED', class: 'ok'
        else
          status_tag 'NO MATCH', class: 'error'
        end
      end
      row :match_method
      row :confidence
      row :candidate_count
      row :duration_seconds
    end

    panel 'Polymarket Side' do
      attributes_table_for resource do
        row :poly_market_title
        row :poly_category
        row :poly_event_slug
        row :poly_condition_id
        row :poly_clob_token_id
        row :simple_trade do
          if resource.simple_trade_id
            link_to "SimpleTrade ##{resource.simple_trade_id}", admin_simple_trade_path(resource.simple_trade_id)
          end
        end
      end
    end

    panel 'Kalshi Side' do
      if resource.matched?
        attributes_table_for resource do
          row :kalshi_ticker
          row :kalshi_event_ticker
          row :kalshi_title
        end
      else
        para 'No Kalshi match found', style: 'color: #999;'
      end
    end

    if resource.error.present?
      panel 'Error / Reason' do
        pre resource.error
      end
    end

    panel 'Market Data (Polymarket Gamma API)' do
      if resource.market_data.present?
        pre JSON.pretty_generate(resource.market_data)
      else
        para 'No market data recorded', style: 'color: #999;'
      end
    end
  end

  csv do
    column :id
    column :matched
    column :match_method
    column :confidence
    column :candidate_count
    column :duration_seconds
    column :poly_condition_id
    column :poly_market_title
    column :poly_category
    column :poly_event_slug
    column :poly_clob_token_id
    column :kalshi_ticker
    column :kalshi_event_ticker
    column :kalshi_title
    column :error
    column :simple_trade_id
    column :admin_user_id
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
