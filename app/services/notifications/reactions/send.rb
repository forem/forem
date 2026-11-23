# send notifications about the new reaction
module Notifications
  module Reactions
    class Send
      Response = Struct.new(:action, :notification_id)
      USER_COLUMNS = %i[id name username profile_image comments_count created_at].freeze
      ARTICLE_COLUMNS = %i[id path title].freeze
      COMMENT_COLUMNS = %i[id user_id processed_html deleted hidden_by_commentable_user].freeze
      private_constant :USER_COLUMNS, :ARTICLE_COLUMNS, :COMMENT_COLUMNS

      def self.call(...)
        new(...).call
      end

      # @param reaction_data [Hash]
      #   * :reactable_id [Integer] - article or comment id
      #   * :reactable_type [String] - "Article" or "Comment"
      #   * :reactable_user_id [Integer] - user id
      #   * :reactable_subforem_id [Integer] - subforem id
      # @param receiver [User] or [Organization]
      def initialize(reaction_data, receiver)
        @reaction = ReactionData.coerce(reaction_data)
        @receiver = receiver
      end

      delegate :user_data, to: Notifications

      # @return [Response, #action, #notification_id]
      def call
        return unless receiver.is_a?(User) || receiver.is_a?(Organization)

        notification_params = build_notification_params
        now = Time.current
        return legacy_upsert_notification(notification_params) unless Notifications.native_bulk_upsert_supported?(now)

        sibling_rows = Reaction.public_category
          .where(reactable_id: reaction.reactable_id, reactable_type: reaction.reactable_type)
          .where.not(reactions: { user_id: reaction.reactable_user_id })
          .joins(:user)
          .order("reactions.created_at" => :desc)
          .pluck(:category, :created_at, :updated_at, :user_id)

        return delete_notification(notification_params) if sibling_rows.empty?

        unique_user_ids = sibling_rows.pluck(3).uniq
        users_by_id = User.select(*USER_COLUMNS).where(id: unique_user_ids).index_by(&:id)
        reactable = load_minimal_reactable

        if reactable && (sql = Notifications.reaction_upsert_sql(
          receiver: receiver,
          subforem_id: reaction.reactable_subforem_id,
          reactable: reactable,
          reactable_type: reaction.reactable_type,
          sibling_rows: sibling_rows,
          users_by_id: users_by_id,
          now: now,
        ))
          result = Notification.connection.exec_query(sql, "Notification Reaction Upsert")
          notification_id = result.rows.dig(0, 0).to_i
          sync(notification_params)
          return Response.new(:saved, notification_id)
        end

        legacy_upsert_notification(notification_params)
      end

      private

      attr_reader :reaction, :receiver

      def build_notification_params
        params = {
          notifiable_type: reaction.reactable_type,
          notifiable_id: reaction.reactable_id,
          subforem_id: reaction.reactable_subforem_id,
          action: "Reaction"
        }
        case receiver
        when User
          params[:user_id] = receiver.id
        when Organization
          params[:organization_id] = receiver.id
        end
        params
      end

      def load_minimal_reactable
        case reaction.reactable_type
        when "Article"
          Article.select(*ARTICLE_COLUMNS).find_by(id: reaction.reactable_id)
        when "Comment"
          comment = Comment.select(*COMMENT_COLUMNS).find_by(id: reaction.reactable_id)
          if comment&.user_id
            author = User.select(:id, :username).find_by(id: comment.user_id)
            comment.association(:user).target = author if author
          end
          comment
        end
      end

      def legacy_upsert_notification(notification_params)
        reaction_siblings = Reaction.public_category.where(reactable_id: reaction.reactable_id,
                                                           reactable_type: reaction.reactable_type)
          .where.not(reactions: { user_id: reaction.reactable_user_id })
          .preload(:reactable).includes(:user).where.not(users: { id: nil })
          .order("reactions.created_at" => :desc)

        aggregated_reaction_siblings = reaction_siblings.map do |sibling|
          { category: sibling.category, created_at: sibling.created_at, user: user_data(sibling.user) }
        end

        if aggregated_reaction_siblings.empty?
          delete_notification(notification_params)
        else
          recent_reaction = reaction_siblings.first
          json_data = reaction_json_data(recent_reaction, aggregated_reaction_siblings)
          notification = Notification.find_or_initialize_by(notification_params)
          previous_siblings_size = notification.json_data&.dig("reaction", "aggregated_siblings")&.size || 0

          notification.json_data = json_data
          notification.notified_at = Time.current
          notification.read = false if json_data[:reaction][:aggregated_siblings].size > previous_siblings_size

          notification_id = save_notification(notification_params, notification)
          sync(notification_params)
          Response.new(:saved, notification_id)
        end
      end

      def delete_notification(params)
        sync(params) if Notification.where(params).delete_all.positive?
        Response.new(:deleted)
      end

      def sync(params)
        Notifications::SyncEvents.debounce(
          user_id: params[:user_id],
          notifiable_type: params[:notifiable_type],
          notifiable_id: params[:notifiable_id],
          action: params[:action],
        )
      end

      # when a notification exists in the DB already it's safe to just save it,
      # when it doesn't, there could be a race condition when 2 jobs try to create
      # duplicate notifications concurrently, in this case upsert is used to
      # rely on PostgreSQL constraints, thus we use `.upsert`
      def save_notification(params, notification)
        if notification.persisted?
          notification.save!
          notification.id
        else
          # in the upsert, we are only interested in updating the following columns:
          # json_data, notified_at, read and the notification params used by `.find_or_initialize_by`
          upsert_columns = %w[json_data notified_at read]
          upsert_attributes = notification.attributes.select { |k| upsert_columns.include?(k) }
          upsert_attributes.merge!(params)

          # unfortunately Rails requires the timestamps to be present even if unused in case of upsert
          # see <https://github.com/rails/rails/issues/35493>
          now = Time.current
          upsert_attributes["created_at"] = upsert_attributes["updated_at"] = now

          # we also need to select the correct index to let PostgreSQL know
          # how to determine conflict on rows
          upsert_index = choose_upsert_index(notification)

          upsert_result = Notification.upsert(
            upsert_attributes,
            unique_by: upsert_index,
            returning: %i[id],
          )

          upsert_result.to_a.first["id"]
        end
      end

      def choose_upsert_index(notification)
        # if none of these is present, we use the two columns for the upsert
        return %i[notifiable_id notifiable_type] unless
          notification.action? || notification.user_id? || notification.organization_id?

        if notification.action?
          return :index_notifications_on_user_notifiable_and_action_not_null if notification.user_id?

          :index_notifications_on_org_notifiable_and_action_not_null
        else
          return :index_notifications_on_user_notifiable_action_is_null if notification.user_id?

          :index_notifications_on_org_notifiable_action_is_null
        end
      end

      def reaction_json_data(recent_reaction, siblings)
        {
          user: user_data(recent_reaction.user),
          reaction: {
            category: recent_reaction.category,
            reactable_type: recent_reaction.reactable_type,
            reactable_id: recent_reaction.reactable_id,
            reactable: {
              path: recent_reaction.reactable.path,
              title: recent_reaction.reactable.title,
              class: {
                name: recent_reaction.reactable.class.name
              }
            },
            aggregated_siblings: siblings,
            updated_at: recent_reaction.updated_at
          }
        }
      end
    end
  end
end
