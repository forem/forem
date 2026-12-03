class CreateExternalNotifications < ActiveRecord::Migration[8.0]
  def change
    create_table :external_notifications do |t|
      t.jsonb :json_data, null: false, default: {}
      t.timestamps
    end
  end
end
