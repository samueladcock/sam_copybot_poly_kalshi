class CreateApiRequestLogs < ActiveRecord::Migration[7.1]
  def change
    create_table :api_request_logs do |t|
      t.string :kind
      t.text :url
      t.jsonb :content

      t.timestamps
    end
  end
end
