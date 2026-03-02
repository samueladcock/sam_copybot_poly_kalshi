# frozen_string_literal: true
ActiveAdmin.register_page "Dashboard" do
  menu priority: 1, label: proc { I18n.t("active_admin.dashboard") }

  content title: proc { I18n.t("active_admin.dashboard") } do
    div class: "px-4 py-8 m-auto max-w-5xl space-y-6" do
      para class: "text-xs text-gray-400 dark:text-gray-600 text-center" do
        text_node "#{DEPLOY_INFO[:sha]} | #{DEPLOY_INFO[:date]}"
      end
    end
  end
end
