class AddMarkedAsSpamAtToArticles < ActiveRecord::Migration[8.0]
  def change
    add_column :articles, :marked_as_spam_at, :datetime
  end
end
