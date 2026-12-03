class AddDraftToSurveys < ActiveRecord::Migration[8.0]
  def change
    add_column :surveys, :draft, :boolean, default: false, null: false
  end
end
