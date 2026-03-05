# frozen_string_literal: true
ActiveAdmin.register_page "Dashboard" do
  menu priority: 1, label: proc { I18n.t("active_admin.dashboard") }

  content title: proc { I18n.t("active_admin.dashboard") } do
    div class: "px-4 py-8 m-auto max-w-5xl space-y-6" do

      panel "Trade Sync" do
        div class: "mt-4" do
          text_node link_to "Sync Trades Now",
            admin_dashboard_sync_trades_path,
            method: :post,
            class: "button",
            data: { confirm: "This will re-poll stuck and recently filled trades. Continue?" }
        end
      end

      para class: "text-xs text-gray-400 dark:text-gray-600 text-center" do
        text_node "#{DEPLOY_INFO[:sha]} | #{DEPLOY_INFO[:date]}"
      end
    end
  end

  page_action :sync_trades, method: :post do
    require 'rake'
    Rails.application.load_tasks
    Rake::Task['simple_trades:sync'].reenable
    Rake::Task['simple_trades:sync'].invoke
    redirect_to admin_dashboard_path, notice: "Trade sync completed"
  end
end
