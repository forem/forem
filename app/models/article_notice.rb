class ArticleNotice < AttributedArticleNotice
  validates :article_id, uniqueness: true
end
