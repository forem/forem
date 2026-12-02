module Articles
  # Marks an article as spam on a moderator's behalf: the article is unpublished, drops out of
  # search indexes, and cannot be published again until a moderator removes the mark.
  module MarkAsSpam
    module_function

    def call(moderator, article)
      article.with_lock do
        article.marked_as_spam_at = Time.current
        Articles::Unpublish.call(moderator, article)
      end
    end
  end
end
