class AddDraftAuthorToAudienceSegments < ActiveRecord::Migration[8.0]
  def change
    add_reference :audience_segments, :draft_author, index: false
  end
end
