class ArticleNotice < ApplicationRecord
  belongs_to :article

  validates :article_id, uniqueness: true
  validates :message, presence: true, length: { maximum: 300 }
  validates :placement, inclusion: { in: %w[body discussion] }
  validates :link_url, url: { allow_blank: true, schemes: %w[https http] }

  after_commit :purge_article

  private

  def purge_article
    EdgeCache::PurgeByKey.call(article.record_key, fallback_paths: [article.path, "#{article.path}/comments"])
  end
end
