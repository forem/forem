class AddReviewedAudienceMembershipTriggers < ActiveRecord::Migration[8.0]
  def up
    safety_assured do
      execute "SET LOCAL lock_timeout = '5s'"
    end

    create_trigger("count_added_audience_members").on(:segmented_users)
      .after(:insert).for_each(:statement).new_as(:added) do
      <<~SQL
        UPDATE audience_segments AS segment
        SET members_count = members_count + batch.size, membership_revision = membership_revision + 1
        FROM (
          SELECT audience_segment_id, COUNT(*) AS size
          FROM added
          GROUP BY audience_segment_id
          ORDER BY audience_segment_id
        ) AS batch
        WHERE segment.id = batch.audience_segment_id AND segment.review_state <> 0;
      SQL
    end

    create_trigger("count_removed_audience_members").on(:segmented_users)
      .after(:delete).for_each(:statement).old_as(:removed) do
      <<~SQL
        UPDATE audience_segments AS segment
        SET members_count = members_count - batch.size, membership_revision = membership_revision + 1
        FROM (
          SELECT audience_segment_id, COUNT(*) AS size
          FROM removed
          GROUP BY audience_segment_id
          ORDER BY audience_segment_id
        ) AS batch
        WHERE segment.id = batch.audience_segment_id AND segment.review_state <> 0;
      SQL
    end

    safety_assured do
      execute <<~SQL
        UPDATE audience_segments SET members_count = (
          SELECT COUNT(*) FROM segmented_users WHERE audience_segment_id = audience_segments.id
        ) WHERE review_state <> 0
      SQL
    end
  end

  def down
    safety_assured do
      execute "SET LOCAL lock_timeout = '5s'"
    end

    drop_trigger("count_removed_audience_members", :segmented_users)
    drop_trigger("count_added_audience_members", :segmented_users)
  end
end
