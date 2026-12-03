class AddPriorityElevationToEvents < ActiveRecord::Migration[8.0]
  def change
    add_column :events, :priority_elevation, :boolean, default: false, null: false
  end
end
