class AddDraftAuthorToSurveys < ActiveRecord::Migration[8.0]
  def change
    add_reference :surveys, :draft_author, index: false
  end
end
