module Articles
  class Attributes
    ATTRIBUTES = %i[archived body_markdown canonical_url description compellingness_score labels
                    edited_at main_image organization_id user_id published clickbait_score
                    title video_thumbnail_url published_at co_author_ids_list video_source_url
                    ai_disclosure_level].freeze

    attr_reader :attributes, :article_user, :organization

    def initialize(attributes, article_user, organization: nil)
      @attributes = attributes
      @article_user = article_user
      @organization = organization
    end

    def for_update(update_edited_at: false)
      allowed_attributes = ATTRIBUTES
      allowed_attributes = allowed_attributes - [:ai_disclosure_level] unless Settings::General.enable_ai_disclosure
      hash = attributes.slice(*allowed_attributes)
      # don't reset the collection when no series was passed
      hash[:collection] = collection if attributes.key?(:series)
      hash[:tag_list] = tag_list if !attributes[:tag_list].nil? || !attributes[:tags].nil?
      hash[:edited_at] = Time.current if update_edited_at
      hash[:published_at] = hash[:published_at].to_datetime if hash[:published_at]
      hash
    end

    private

    def collection
      return unless attributes[:series].present?

      # An explicit blank organization ID selects a personal series.
      org = if attributes.key?(:organization_id)
              Organization.find_by(id: attributes[:organization_id]) if attributes[:organization_id].present?
            else
              organization
            end
      Collection.find_series(attributes[:series], article_user, organization: org)
    end

    def tag_list
      if attributes[:tag_list]
        attributes[:tag_list]
      elsif attributes[:tags]
        attributes[:tags].join(", ")
      end
    end
  end
end
