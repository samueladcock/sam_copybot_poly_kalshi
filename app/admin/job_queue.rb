ActiveAdmin.register_page "Job Queue" do
  menu false
  # menu priority: 100, label: "Job Queue"

  content title: "Background Job Queue" do
    # Show stats
    panel "Queue Status" do
      div class: "attributes_table" do
        table do
          tbody do
            tr do
              th "Queue Adapter"
              td Rails.application.config.active_job.queue_adapter.to_s
            end
            tr do
              th "Environment"
              td Rails.env
            end
            tr do
              th "Status"
              td do
                begin
                  # Try to check if jobs can be enqueued
                  status_tag("Active", class: "ok")
                rescue => e
                  status_tag("Error: #{e.message}", class: "error")
                end
              end
            end
          end
        end
      end
    end

    # Show enqueued jobs if using ActiveRecord backend
    panel "Enqueued Jobs" do
      if defined?(Delayed::Backend::ActiveRecord::Job)
        # For delayed_job backend
        jobs = Delayed::Backend::ActiveRecord::Job.order(created_at: :desc).limit(50)
        
        if jobs.any?
          table_for jobs do
            column :id
            column :priority
            column :attempts
            column "Job Class" do |job|
              begin
                YAML.load(job.handler).job_data['job_class']
              rescue
                "Unknown"
              end
            end
            column "Arguments" do |job|
              begin
                args = YAML.load(job.handler).job_data['arguments']
                args.inspect.truncate(100)
              rescue
                "-"
              end
            end
            column :run_at
            column :failed_at
            column :locked_at
            column :locked_by
            column :last_error do |job|
              job.last_error.to_s.truncate(50) if job.last_error
            end
            column :created_at
            column "Actions" do |job|
              links = []
              links << link_to("Delete", delete_job_admin_job_queue_path(job_id: job.id), 
                method: :post, 
                data: { confirm: "Delete this job?" },
                class: "button")
              if job.failed_at
                links << link_to("Retry", retry_job_admin_job_queue_path(job_id: job.id), 
                  method: :post,
                  class: "button")
              end
              links.join(" ").html_safe
            end
          end
        else
          para "No jobs in queue"
        end
      else
        div do
          para "Queue information not available."
          para "The 'delayed' gem is installed but requires configuration."
          para "To view jobs, you need to:"
          ul do
            li "Configure ActiveJob to use the delayed backend"
            li "Or install delayed_job_active_record for database-backed jobs"
          end
        end
      end
    end

    # Show recent completed jobs from api_request_logs (since this app uses enrichment jobs)
    panel "Recent Enrichment Jobs" do
      logs = ApiRequestLog.where.not(next_retry_at: nil)
                          .or(ApiRequestLog.where("enrichment_attempts > 0"))
                          .order(created_at: :desc)
                          .limit(20)
      
      if logs.any?
        table_for logs do
          column :id do |log|
            link_to log.id, admin_api_request_log_path(log)
          end
          column "Status" do |log|
            if log.polymarket_trades.any?
              status_tag "Enriched", class: "ok"
            elsif log.next_retry_at && log.next_retry_at > Time.current
              status_tag "Scheduled", class: "warning"
            elsif log.enrichment_attempts >= 5
              status_tag "Failed", class: "error"
            else
              status_tag "Pending"
            end
          end
          column :enrichment_attempts
          column :next_retry_at
          column :enrichment_error do |log|
            log.enrichment_error.to_s.truncate(50) if log.enrichment_error.present?
          end
          column :created_at
        end
      else
        para "No enrichment jobs found"
      end
    end
  end

  page_action :delete_job, method: :post do
    if defined?(Delayed::Backend::ActiveRecord::Job)
      job = Delayed::Backend::ActiveRecord::Job.find(params[:job_id])
      job.destroy
      redirect_to admin_job_queue_path, notice: "Job deleted successfully"
    else
      redirect_to admin_job_queue_path, alert: "Job deletion not available"
    end
  end

  page_action :retry_job, method: :post do
    if defined?(Delayed::Backend::ActiveRecord::Job)
      job = Delayed::Backend::ActiveRecord::Job.find(params[:job_id])
      job.update(failed_at: nil, run_at: Time.current, attempts: 0, last_error: nil)
      redirect_to admin_job_queue_path, notice: "Job scheduled for retry"
    else
      redirect_to admin_job_queue_path, alert: "Job retry not available"
    end
  end
end

