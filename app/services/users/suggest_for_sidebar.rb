module Users
  class SuggestForSidebar
    def self.call(user, given_tag)
      new(user, given_tag).suggest
    end

    def initialize(user, given_tag)
      @user = user
      @given_tag = given_tag
      # TODO: This code got moved from elsewhere, but 25 seems to be geared
      # towards DEV and may not work for smaller communities.
      @minimum_reaction_count = Rails.env.production? ? 25 : 0
    end

    def suggest
      return User.none unless user

      suggested_user_ids = Rails.cache.fetch(generate_cache_name, expires_in: 120.hours) do
        (reputable_user_ids + random_user_ids).uniq
      end
      User.select(:id, :name, :username, :profile_image).where(id: suggested_user_ids)
    end

    private

    attr_reader :user, :given_tag, :minimum_reaction_count

    def generate_cache_name
      subforem_key = if Subforem.disabled_by_env?
                       "all"
                     else
                       RequestStore.store.values_at(:subforem_id, :default_subforem_id, :root_subforem_id).join(":")
                     end
      "tag-#{given_tag}-user-#{user.id}-#{user.last_followed_at}/tag-follow-suggestions/#{subforem_key}"
    end

    def active_authors_for_given_tags
      scope = Article.published.from_subforem
      scope = scope.cached_tagged_with_any([given_tag]) if given_tag.present?

      @active_authors_for_given_tags ||= scope
        .where(public_reactions_count: minimum_reaction_count..)
        .where(published_at: 4.months.ago..)
        .not_authored_by([user.id] + user.following_by_type("User"))
        .pluck(:user_id)
    end

    def reputable_user_ids
      User.where(id: active_authors_for_given_tags).order(reputation_modifier: :desc).limit(20).ids
    end

    def random_user_ids
      User.where(id: active_authors_for_given_tags).order(Arel.sql("RANDOM()")).limit(20).ids
    end
  end
end
