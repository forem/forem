module Api
  module V1
    class OrganizationPageManagementController < ApiController
      before_action :authenticate!

      def update
        attributes = request.request_parameters
        unless OrganizationPageManagementPolicy.new(@user, attributes.keys).update?
          return render json: { error: "forbidden", status: 403 }, status: :forbidden
        end

        unless attributes.all? { |key, value| valid_field?(key, value) }
          return error_unprocessable_entity("Invalid page management field value")
        end

        organization = Organization.find(params[:id])
        actor = FeatureFlag::Actor[organization]
        unless apply_page_management_update(organization, actor, attributes)
          return error_unprocessable_entity("Cannot change website domain on a verified organization")
        end

        render json: serialized_organization(organization, actor)
      end

      private

      def apply_page_management_update(organization, actor, attributes)
        branding = attributes.except("org_readme")
        updated = false
        organization.with_lock do
          next if verified_url_change_forbidden?(organization, branding)

          organization.update!(branding) if branding.any?
          fields = branding.keys & organization.saved_changes.keys
          if attributes.key?("org_readme") && update_readme(actor, attributes.fetch("org_readme"))
            fields << "org_readme"
          end
          log_page_management_update(organization, fields)
          updated = true
        end
        updated
      end

      def verified_url_change_forbidden?(organization, branding)
        return false if @user.super_admin?
        return false unless organization.verified? && branding.key?("url")

        new_url = branding["url"]
        return false if organization.url.blank? && new_url.blank?

        !Organization.same_url_host?(organization.url, new_url)
      end

      def log_page_management_update(organization, fields)
        payload = {
          "action" => "api_organization_page_management_update",
          "organization_id" => organization.id,
          "fields" => fields
        }
        payload["verification_reset"] = true if organization.saved_change_to_verified?
        Audit::Logger.log(:admin_api, @user, payload)
      end

      def serialized_organization(organization, actor)
        organization.slice(
          :id, :slug, :bg_color_hex, :text_color_hex, :header_cta, :summary, :tag_line, :url
        ).merge(
          cover_image: organization.cover_image.url,
          org_readme: FeatureFlag.uncached.enabled?(:org_readme, actor),
        )
      end

      def update_readme(actor, value)
        enabled = [true, "true"].include?(value)
        previous = FeatureFlag.uncached[:org_readme].actors_value.include?(actor.flipper_id.to_s)
        enabled ? FeatureFlag.enable(:org_readme, actor) : FeatureFlag.disable(:org_readme, actor)
        previous != enabled
      end

      def valid_field?(key, value)
        case key
        when "org_readme"
          [true, false].include?(value) ||
            (request.media_type == "multipart/form-data" && %w[true false].include?(value))
        when "cover_image" then value.is_a?(ActionDispatch::Http::UploadedFile)
        when "header_cta" then valid_cta?(value)
        else value.nil? || value.is_a?(String)
        end
      end

      def valid_cta?(value)
        return false unless value.is_a?(Hash) && (value.keys - %w[text url links]).empty?
        return false unless value.except("links").values.all?(String)
        return true unless value.key?("links")

        value["links"].is_a?(Array) && value["links"].all? do |link|
          link.is_a?(Hash) && (link.keys - %w[text url logo_url]).empty? && link.values.all?(String)
        end
      end
    end
  end
end
