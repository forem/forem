class AddBillboardIdToSurveyCompletions < ActiveRecord::Migration[8.0]
  def up
    add_column :survey_completions, :billboard_id, :bigint
    add_foreign_key :survey_completions, :display_ads, column: :billboard_id, on_delete: :nullify, validate: false
  end

  def down
    safety_assured do
      remove_foreign_key :survey_completions, :display_ads, column: :billboard_id
      remove_column :survey_completions, :billboard_id, :bigint
    end
  end
end
