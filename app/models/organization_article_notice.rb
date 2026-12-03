class OrganizationArticleNotice < AttributedArticleNotice
  belongs_to :organization

  validates :article_id, uniqueness: { scope: :organization_id }
  validate :organization_publishes_article

  private

  def organization_publishes_article
    errors.add(:organization, :invalid) unless organization_id == article&.organization_id
  end
end
