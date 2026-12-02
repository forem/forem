class Podcast < ApplicationRecord
  resourcify

  include Images::Profile.for(:profile_image_url)

  belongs_to :creator, class_name: "User", inverse_of: :created_podcasts, optional: true

  has_many :podcast_episodes, dependent: :destroy

  # order here is important, the :through association has to be defined after the m2m
  has_many :podcast_ownerships, dependent: :destroy
  has_many :owners, through: :podcast_ownerships

  mount_uploader :image, ProfileImageUploader
  mount_uploader :pattern_image, ProfileImageUploader

  validates :main_color_hex, :title, :feed_url, :image, presence: true
  validates :main_color_hex, format: /\A([a-fA-F]|[0-9]){6}\Z/
  validates :feed_url, uniqueness: true, url: { schemes: %w[https http] }
  validates :website_url, :itunes_url, :overcast_url, :android_url, :soundcloud_url,
            url: { allow_blank: true, schemes: %w[https http] }

  extend UniqueAcrossModels
  unique_across_models :slug

  after_destroy :bust_cache
  after_save :bust_cache

  scope :reachable, -> { where(id: PodcastEpisode.reachable.select(:podcast_id)) }
  scope :featured, -> { where(featured: true) }
  scope :published, -> { where(published: true) }
  scope :available, -> { reachable.published }
  scope :eager_load_serialized_data, -> { includes(:user, :podcast, :tags) }

  alias_attribute :path, :slug
  alias_method :profile_image_url, :image_url
  alias_attribute :name, :title

  def existing_episode(item)
    # media_url and guid are unique across all podcasts, but a title or website_url is only
    # a duplicate when it belongs to this podcast's own episodes.
    episode = PodcastEpisode.where(media_url: item.enclosure_url)
      .or(podcast_episodes.where(title: item.title))
      .or(PodcastEpisode.where(guid: item.guid.to_s)).presence
    # if unique_website_url? is set to true (the default value), we try to find an episode by website_url as well
    # if unique_website_url? is set to false it usually means that website_url is the same for different episodes
    episode ||= podcast_episodes.where(website_url: item.link).presence if item.link.present? && unique_website_url?
    episode.to_a.first
  end

  def admins
    User.with_role(:podcast_admin, self)
  end

  def image_90
    profile_image_url_for(length: 90)
  end

  private

  def bust_cache
    Podcasts::BustCacheWorker.perform_async(path) if path.present?

    previous_slug = saved_change_to_slug&.first
    return if previous_slug.blank? || previous_slug == slug

    Podcasts::BustCacheWorker.perform_async(previous_slug)
  end
end
