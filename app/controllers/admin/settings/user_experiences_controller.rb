module Admin
  module Settings
    class UserExperiencesController < Admin::Settings::BaseController
      def create
        super
        return unless response.successful? && settings_params.key?(:public)

        EdgeCache::PurgeByKey.call("robots_page", fallback_paths: "/robots.txt")
      end
    end
  end
end
