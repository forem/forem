class AttributedArticleNotice < ApplicationRecord
  self.abstract_class = true

  belongs_to :article

  validates :message, presence: true, length: { maximum: 300 }
  validates :placement, inclusion: { in: %w[body discussion] }
  validates :link_url, url: { allow_blank: true, schemes: %w[https http] }
  validate :link_url_has_host

  after_commit :purge_article

  private

  def link_url_has_host
    return if link_url.blank?

    errors.add(:link_url, :url) if Addressable::URI.parse(link_url).host.blank?
  rescue Addressable::URI::InvalidURIError
    errors.add(:link_url, :url)
  end

  def purge_article
    EdgeCache::PurgeByKey.call(article.record_key, fallback_paths: [article.path, "#{article.path}/comments"])
  end
end
