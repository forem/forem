class TrackReviewedAudienceMembership < ActiveRecord::Migration[8.0]
  def up
    safety_assured do
      change_table :audience_segments, bulk: true do |table|
        table.bigint :members_count, :membership_revision, default: 0, null: false
      end
    end
  end

  def down
    safety_assured { remove_columns :audience_segments, :membership_revision, :members_count }
  end
end
