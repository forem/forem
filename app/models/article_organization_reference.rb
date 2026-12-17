# Records that an article points readers at an organization, and how it does so.
# Rebuilt by Articles::SyncOrganizationReferencesWorker whenever the article's body or
# published state changes. An article never references its own organization.
class ArticleOrganizationReference < ApplicationRecord
  belongs_to :article
  belongs_to :organization

  # embed: an {% organization %} / {% org %} liquid tag
  # link: a link to the organization's page or one of its posts on this Forem
  # mention: an @slug mention of the organization
  enum :source, { embed: 0, link: 1, mention: 2 }

  validates :article_id, uniqueness: { scope: %i[organization_id source] }
end
