class AddRepeatVisitDiscountToFeedConfigs < ActiveRecord::Migration[8.0]
  def change
    add_column :feed_configs, :feed_repeat_visit_discount, :float, default: 0.0, null: false
  end
end
