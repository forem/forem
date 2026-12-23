class AddCreatedViaToArticles < ActiveRecord::Migration[8.0]
  def change
    # Nullable without a default: the origin of existing articles is unknown.
    add_column :articles, :created_via, :integer
  end
end
