# frozen_string_literal: true
ActiveAdmin.register_page "Dashboard" do
  menu priority: 1, label: proc { I18n.t("active_admin.dashboard") }

  content title: proc { I18n.t("active_admin.dashboard") } do
    div class: "px-4 py-8 m-auto max-w-5xl space-y-6" do

      if current_admin_user.superadmin?
      panel "Test Mode" do
        status = current_admin_user.test_mode? ? "ON" : "OFF"
        status_class = current_admin_user.test_mode? ? "text-orange-600 font-bold" : "text-green-600 font-bold"
        div class: "flex items-center gap-4" do
          span "Test Mode: "
          span status, class: status_class
          form action: admin_dashboard_toggle_test_mode_path, method: :post, style: "display:inline" do |f|
            input type: :hidden, name: :authenticity_token, value: form_authenticity_token
            input type: :submit,
              value: current_admin_user.test_mode? ? "Disable Test Mode" : "Enable Test Mode",
              class: "button"
          end
        end
        if current_admin_user.test_mode?
          para "CSV exports are limited to the last 50 records.", class: "text-sm text-gray-500 mt-2"
        end
      end

      panel "Trade Sync" do
        form action: admin_dashboard_sync_trades_path, method: :post do |f|
          input type: :hidden, name: :authenticity_token, value: form_authenticity_token

          div class: "flex items-center gap-4" do
            label "Lookback window:", for: "lookback_hours"
            select name: "lookback_hours", id: "lookback_hours" do
              option "Last 1 hour", value: 1, selected: :selected
              option "Last 24 hours", value: 24
              option "Last 3 days", value: 72
              option "Last 7 days", value: 168
              option "Last 14 days", value: 336
              option "Last 30 days", value: 720
            end

            input type: :submit, value: "Sync Trades Now", class: "button",
              data: { confirm: "This will re-poll stuck and recently filled trades. Continue?" }
          end
        end
      end
      end

      para class: "text-xs text-gray-400 dark:text-gray-600 text-center" do
        text_node "#{DEPLOY_INFO[:sha]} | #{DEPLOY_INFO[:date]}"
      end
    end
  end

  page_action :toggle_test_mode, method: :post do
    unless current_admin_user.superadmin?
      redirect_to admin_dashboard_path, alert: "Unauthorized"
      return
    end

    current_admin_user.update!(test_mode: !current_admin_user.test_mode?)
    status = current_admin_user.test_mode? ? "enabled" : "disabled"
    redirect_to admin_dashboard_path, notice: "Test mode #{status}"
  end

  page_action :sync_trades, method: :post do
    unless current_admin_user.superadmin?
      redirect_to admin_dashboard_path, alert: "Unauthorized"
      return
    end

    lookback = params[:lookback_hours] || 1
    ENV['LOOKBACK_HOURS'] = lookback.to_s

    require 'rake'
    Rails.application.load_tasks
    Rake::Task['simple_trades:sync'].reenable
    Rake::Task['simple_trades:sync'].invoke

    redirect_to admin_dashboard_path, notice: "Trade sync completed (lookback: #{lookback}h)"
  end
end
