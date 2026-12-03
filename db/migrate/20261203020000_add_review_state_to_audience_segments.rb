class AddReviewStateToAudienceSegments < ActiveRecord::Migration[8.0]
  def change
    add_column :audience_segments, :review_state, :integer, default: 0, null: false
  end
end
