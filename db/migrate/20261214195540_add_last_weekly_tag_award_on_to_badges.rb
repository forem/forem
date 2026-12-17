class AddLastWeeklyTagAwardOnToBadges < ActiveRecord::Migration[8.0]
  def change
    add_column :badges, :last_weekly_tag_award_on, :date
  end
end
