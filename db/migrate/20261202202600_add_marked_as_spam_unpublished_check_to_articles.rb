class AddMarkedAsSpamUnpublishedCheckToArticles < ActiveRecord::Migration[8.0]
  def change
    add_check_constraint :articles, "marked_as_spam_at IS NULL OR published = false",
                         name: "check_articles_marked_as_spam_unpublished", validate: false
  end
end
