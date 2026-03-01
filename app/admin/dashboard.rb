# frozen_string_literal: true
ActiveAdmin.register_page "Dashboard" do
  menu priority: 1, label: proc { I18n.t("active_admin.dashboard") }

  content title: proc { I18n.t("active_admin.dashboard") } do
    div class: "px-4 py-8 m-auto max-w-3xl" do
      div class: "rounded-lg border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-6" do
        h3 "Deploy Info", class: "text-lg font-semibold text-gray-900 dark:text-gray-200 mb-4"
        div class: "space-y-2" do
          para class: "text-sm text-gray-700 dark:text-gray-400" do
            strong "Last deploy: "
            text_node DEPLOY_INFO[:date]
          end
          para class: "text-sm text-gray-700 dark:text-gray-400" do
            strong "Commit: "
            code DEPLOY_INFO[:sha], class: "bg-gray-100 dark:bg-gray-700 px-1.5 py-0.5 rounded text-xs"
          end
        end
      end
    end
  end
end
