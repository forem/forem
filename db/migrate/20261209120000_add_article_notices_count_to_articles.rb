class AddArticleNoticesCountToArticles < ActiveRecord::Migration[8.0]
  def change
    add_column :articles, :article_notices_count, :integer, default: 0, null: false
  end
end
