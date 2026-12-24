class AddPersonalizationToProfileDrafts < ActiveRecord::Migration[8.0]
  def up
    safety_assured do
      change_table :profile_drafts, bulk: true do |t|
        t.string :cover, null: false, default: "city"
        t.text :intro
        t.string :invitation
      end
    end
  end

  def down
    safety_assured { remove_columns :profile_drafts, :cover, :intro, :invitation }
  end
end
