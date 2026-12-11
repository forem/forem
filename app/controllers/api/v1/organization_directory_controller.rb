module Api
  module V1
    class OrganizationDirectoryController < ApiController
      PRIORITY_RANGE = (-(2**31))...(2**31)
      BOOLEAN_VALUES = [true, false].freeze

      before_action :authenticate!

      def update
        attributes = request.request_parameters
        unless OrganizationDirectoryPolicy.new(@user, attributes.keys).update?
          return render json: { error: "forbidden", status: 403 }, status: :forbidden
        end

        unless valid_types?(attributes)
          return error_unprocessable_entity("Invalid directory field value")
        end

        organization = Organization.find(params[:id])
        Organization.transaction do
          organization.update!(attributes)
          Audit::Logger.log(:admin_api, @user, { "action" => "api_organization_directory_update",
                                                 "organization_id" => organization.id, "fields" => attributes.keys })
        end
        render json: organization.slice(:id, :slug, *SubPermissions::DIRECTORY_FIELDS.keys)
      end

      private

      def valid_types?(attributes)
        attributes.all? do |key, value|
          case key
          when "directory_intro" then value.nil? || value.is_a?(String)
          when "directory_categories" then value.is_a?(Array) && value.all?(String)
          when "directory_priority" then value.is_a?(Integer) && PRIORITY_RANGE.cover?(value)
          when "directory_featured" then value.nil? || BOOLEAN_VALUES.include?(value)
          end
        end
      end
    end
  end
end
