module Api
  module Admin
    module UserIdentitiesController
      extend ActiveSupport::Concern

      IDENTITY_RENDER_COLUMNS = %i[id user_id provider uid created_at].freeze
      BULK_IDENTITY_LIMIT = 1_000
      BULK_RECOVERY_RETRIES = 2
      # Keeps (provider, uid) well under PostgreSQL's ~2.7KB B-tree tuple limit
      # so one oversized uid can't abort the whole batched INSERT.
      BULK_UID_MAX_BYTES = 2_000

      def index
        target = User.select(:id).find(params[:user_id])
        @identities = target.identities.select(IDENTITY_RENDER_COLUMNS).order(created_at: :asc)
        render json: { identities: @identities.map { |identity| serialize_identity(identity) } }
      end

      def create
        target = params[:username].present? ? User.find(params[:user_id]) : User.select(:id).find(params[:user_id])
        provider = params.require(:provider)
        uid = params.require(:uid).to_s

        ensure_enabled_provider!(provider)

        already_linked = false
        if params[:username].present?
          ActiveRecord::Base.transaction do
            @identity, already_linked = resolve_identity_for_link(target, provider, uid)
            update_provider_username(target, provider, params[:username])
          end
        else
          @identity, already_linked = resolve_identity_for_link(target, provider, uid)
        end

        if already_linked
          render json: serialize_identity(@identity), status: :ok
          return
        end

        audit!(slug: "link_identity",
               data: {
                 "target_user_id" => target.id,
                 "identity_id" => @identity.id,
                 "provider" => provider,
                 "uid" => uid
               })
        render json: serialize_identity(@identity), status: :created
      end

      def destroy
        target = User.find(params[:user_id])
        identity = target.identities.select(:id, :provider, :uid).find_by(id: params[:id])
        unless identity
          raise Api::Admin::ApiError.new(
            :identity_not_found, I18n.t("admin_api.errors.identity_not_found"), status: 404
          )
        end

        provider = identity.provider
        uid = identity.uid
        identity_id = identity.id

        identity.delete
        update_provider_username(target, provider, nil)
        target.github_repos.destroy_all if provider.to_sym == :github

        audit!(slug: "unlink_identity",
               data: {
                 "target_user_id" => target.id,
                 "identity_id" => identity_id,
                 "provider" => provider,
                 "uid" => uid
               })
        head :no_content
      end

      # Links a batch of identities in one request (the Core -> DEV reverse-link
      # seed is millions of accounts; one HTTP call per identity would take
      # days against the API rate limits). Every entry gets a per-item result
      # - created / already_linked / conflict / not_found / invalid - so one
      # bad row never fails the batch, and the whole batch is audited once.
      def bulk_create
        provider = params.require(:provider)
        ensure_enabled_provider!(provider)

        entries = bulk_entries!
        preload = bulk_preload(provider, entries)
        @results = bulk_link_entries(provider, entries, preload)

        audit!(slug: "bulk_link_identities",
               data: {
                 "provider" => provider,
                 "count" => entries.size,
                 "statuses" => @results.pluck("status").tally
               })
        render json: { results: @results }, status: :ok
      end

      private

      def ensure_enabled_provider!(provider)
        return if Authentication::Providers.enabled?(provider)

        raise Api::Admin::ApiError.new(:unknown_provider,
                                       I18n.t("admin_api.errors.unknown_provider", provider: provider),
                                       status: 422)
      end

      def bulk_entries!
        entries = params[:identities]
        return entries if entries.is_a?(Array) && entries.size.between?(1, BULK_IDENTITY_LIMIT)

        raise Api::Admin::ApiError.new(
          :invalid_identities,
          I18n.t("admin_api.errors.invalid_identities", limit: BULK_IDENTITY_LIMIT),
          status: 422,
        )
      end

      # Three queries for the whole batch instead of three per row — at 1,000
      # rows per request and ~2M links total, per-row lookups would hammer
      # the DB. Same-batch duplicates (by uid or by user) resolve against
      # in-memory reservations; ON CONFLICT DO NOTHING covers races with
      # concurrent writers.
      def bulk_preload(provider, entries)
        objects = entries.select { |entry| bulk_entry_object?(entry) }
        user_ids = objects.filter_map { |entry| entry[:user_id].presence }
        uids = objects.filter_map do |entry|
          uid = entry[:uid].to_s
          uid unless invalid_bulk_uid?(uid)
        end
        {
          user_ids: User.where(id: user_ids).ids.to_set,
          identities_by_user: Identity.where(provider: provider, user_id: user_ids)
            .select(:id, :user_id, :uid)
            .index_by(&:user_id),
          taken_uids: Identity.where(provider: provider, uid: uids).pluck(:uid).to_set
        }
      end

      # Strings also respond to #[], so require an actual object entry.
      def bulk_entry_object?(entry)
        entry.is_a?(ActionController::Parameters) || entry.is_a?(Hash)
      end

      def invalid_bulk_uid?(uid)
        uid.blank? || uid.bytesize > BULK_UID_MAX_BYTES || uid.include?("\0") || !uid.valid_encoding?
      end

      # Resolves invalid, missing, already-linked, and conflicting entries in
      # memory, then writes all new identities in one batched INSERT ... ON
      # CONFLICT DO NOTHING RETURNING query. When a concurrent write skips a
      # reservation that has in-batch dependents, rolls back and replays in
      # input order; on a deleted-user FK error, refreshes target users and
      # retries with bounded recovery.
      def bulk_link_entries(provider, entries, preload)
        fk_attempts = 0
        begin
          plan = plan_bulk_entries(entries, preload)
          return plan[:results] if plan[:pending_inserts].empty?
          return plan[:results] if flush_bulk_inserts!(provider, plan)

          entries.map { |entry| replay_bulk_entry(provider, entry, preload) }
        rescue ActiveRecord::InvalidForeignKey
          # Rebuild the whole preload: identities may also have changed since planning.
          preload.replace(bulk_preload(provider, entries))
          fk_attempts += 1
          retry if fk_attempts <= BULK_RECOVERY_RETRIES

          entries.map { |entry| replay_bulk_entry(provider, entry, preload) }
        end
      end

      def plan_bulk_entries(entries, preload)
        plan = {
          results: Array.new(entries.size), pending_inserts: [],
          pending_by_user: {}, reserved_uids: Set.new, has_dependents: false
        }
        entries.each_with_index do |entry, index|
          error_result, user_id, uid = parse_bulk_entry(entry, preload)
          if error_result
            plan[:results][index] = error_result
          else
            queue_or_resolve_preloaded_identity(user_id, uid, index, preload, plan)
          end
        end
        plan
      end

      def parse_bulk_entry(entry, preload)
        return [{ "user_id" => nil, "status" => "invalid" }, nil, nil] unless bulk_entry_object?(entry)

        user_id = entry[:user_id]
        uid = entry[:uid].to_s
        if user_id.blank? || invalid_bulk_uid?(uid)
          return [{ "user_id" => user_id, "status" => "invalid" }, nil, nil]
        end

        resolved_user_id = user_id.to_i
        unless preload[:user_ids].include?(resolved_user_id)
          return [{ "user_id" => resolved_user_id, "status" => "not_found" }, nil, nil]
        end

        [nil, resolved_user_id, uid]
      end

      def queue_or_resolve_preloaded_identity(user_id, uid, index, preload, plan)
        existing = preload[:identities_by_user][user_id]
        if existing
          plan[:results][index] = existing_identity_result(user_id, uid, existing)
          return
        end

        pending = plan[:pending_by_user][user_id]
        if pending
          if pending[:uid] == uid
            pending[:repeat_slots] << index
          else
            plan[:has_dependents] = true
            plan[:results][index] = conflict_result(user_id, "user_already_has_identity_for_provider")
          end
          return
        end

        if preload[:taken_uids].include?(uid) || plan[:reserved_uids].include?(uid)
          plan[:has_dependents] = true if plan[:reserved_uids].include?(uid)
          plan[:results][index] = conflict_result(user_id, "identity_uid_taken")
          return
        end

        plan[:pending_by_user][user_id] = { uid: uid, repeat_slots: [] }
        plan[:reserved_uids] << uid
        plan[:pending_inserts] << { slot: index, user_id: user_id, uid: uid }
      end

      def existing_identity_result(user_id, uid, existing)
        if existing.uid == uid
          return { "user_id" => user_id, "identity_id" => existing.id, "status" => "already_linked" }
        end

        conflict_result(user_id, "user_already_has_identity_for_provider")
      end

      def conflict_result(user_id, error_code)
        { "user_id" => user_id, "status" => "conflict", "error_code" => error_code }
      end

      def flush_bulk_inserts!(provider, plan)
        now = Time.current
        rows = plan[:pending_inserts].map do |item|
          { user_id: item[:user_id], provider: provider, uid: item[:uid], created_at: now, updated_at: now }
        end
        inserted_ids_by_user = execute_bulk_insert(rows, rollback_on_partial: plan[:has_dependents])
        return false unless inserted_ids_by_user

        apply_bulk_insert_results!(plan, inserted_ids_by_user)
        true
      end

      def execute_bulk_insert(rows, rollback_on_partial:)
        with_deadlock_retry do
          inserted = nil
          with_savepoint_if(rollback_on_partial) do
            inserted = Identity.insert_all(rows, returning: %i[id user_id])
              .each_with_object({}) { |row, memo| memo[row["user_id"].to_i] = row["id"].to_i }
            if rollback_on_partial && inserted.size < rows.size
              inserted = nil
              raise ActiveRecord::Rollback
            end
          end
          inserted
        end
      end

      def apply_bulk_insert_results!(plan, inserted_ids_by_user)
        results = plan[:results]
        plan[:pending_inserts].each do |item|
          user_id = item[:user_id]
          inserted_id = inserted_ids_by_user[user_id]
          repeat_slots = plan[:pending_by_user][user_id][:repeat_slots]

          if inserted_id
            results[item[:slot]] = { "user_id" => user_id, "identity_id" => inserted_id, "status" => "created" }
            repeat_slots.each do |slot|
              results[slot] = { "user_id" => user_id, "identity_id" => inserted_id, "status" => "already_linked" }
            end
          else
            results[item[:slot]] = conflict_result(user_id, "identity_uid_taken")
            repeat_slots.each { |slot| results[slot] = conflict_result(user_id, "identity_uid_taken") }
          end
        end
      end

      def replay_bulk_entry(provider, entry, preload)
        error_result, user_id, uid = parse_bulk_entry(entry, preload)
        return error_result if error_result

        existing = preload[:identities_by_user][user_id]
        return existing_identity_result(user_id, uid, existing) if existing
        return conflict_result(user_id, "identity_uid_taken") if preload[:taken_uids].include?(uid)

        identity = insert_replay_identity(user_id: user_id, provider: provider, uid: uid)
        if identity == :not_found
          preload[:user_ids].delete(user_id)
          return { "user_id" => user_id, "status" => "not_found" }
        end
        return conflict_result(user_id, "identity_uid_taken") unless identity

        preload[:taken_uids] << uid
        preload[:identities_by_user][user_id] = identity
        { "user_id" => user_id, "identity_id" => identity.id, "status" => "created" }
      end

      def insert_replay_identity(user_id:, provider:, uid:)
        with_deadlock_retry do
          with_savepoint_if(false) { insert_verified_identity!(user_id: user_id, provider: provider, uid: uid) }
        end
      rescue ActiveRecord::InvalidForeignKey
        :not_found
      end

      def with_savepoint_if(needed, &block)
        return yield unless needed || Identity.connection.transaction_open?

        ActiveRecord::Base.transaction(requires_new: true, &block)
      end

      # A deadlock aborts the whole statement/transaction (nothing written), so retry is safe.
      def with_deadlock_retry
        attempts = 0
        begin
          yield
        rescue ActiveRecord::Deadlocked
          attempts += 1
          retry if attempts <= BULK_RECOVERY_RETRIES
          raise
        end
      end

      # Returns [identity, already_linked]. Raises Api::Admin::ApiError for the
      # strict-fail-closed conflict states (user has different uid for provider,
      # or uid already linked to another user). Uses ON CONFLICT DO NOTHING
      # RETURNING to avoid a separate `Identity.exists?(provider:, uid:)` round-trip
      # and handle concurrent insert races without PostgreSQL unique-violation errors.
      def resolve_identity_for_link(target, provider, uid)
        existing_for_user = target.identities.select(IDENTITY_RENDER_COLUMNS).find_by(provider: provider)
        if existing_for_user
          return [existing_for_user, true] if existing_for_user.uid == uid

          raise Api::Admin::ApiError.new(
            :user_already_has_identity_for_provider,
            I18n.t("admin_api.errors.user_already_has_identity_for_provider", provider: provider),
            status: 409,
          )
        end

        identity = insert_verified_identity!(user_id: target.id, provider: provider, uid: uid)
        return [identity, false] if identity

        raise Api::Admin::ApiError.new(
          :identity_uid_taken,
          I18n.t("admin_api.errors.identity_uid_taken", uid: uid, provider: provider),
          status: 409,
        )
      end

      # Skips ActiveRecord uniqueness queries on (provider, uid) and
      # (provider, user_id) because unique DB indexes enforce them atomically
      # via INSERT ... ON CONFLICT DO NOTHING RETURNING. Returns nil on conflict.
      def insert_verified_identity!(user_id:, provider:, uid:)
        if uid.blank?
          identity = Identity.new(user_id: user_id, provider: provider, uid: uid)
          identity.validate
          raise ActiveRecord::RecordInvalid, identity
        end

        now = Time.current
        result = Identity.insert_all(
          [{ user_id: user_id, provider: provider, uid: uid, created_at: now, updated_at: now }],
          returning: IDENTITY_RENDER_COLUMNS,
        )
        row = result.first
        return unless row

        Identity.instantiate(row)
      end

      def serialize_identity(identity)
        {
          id: identity.id,
          provider: identity.provider,
          uid: identity.uid,
          created_at: identity.created_at
        }
      end

      # Uses `update` (not `update_column`) so the User model's
      # `before_validation clean_provider_username` and uniqueness check on
      # `<provider>_username` run, matching the existing admin UI's
      # `remove_identity` action. Short-circuits when the normalized value is
      # unchanged to avoid a no-op User save, role validations, and Algolia sync.
      def update_provider_username(user, provider, username)
        field = "#{provider}_username"
        return unless user.respond_to?(:"#{field}=")

        cleaned_username = username.presence
        return if user.public_send(field) == cleaned_username
        return if user.update(field => cleaned_username)

        raise ActiveRecord::RecordInvalid, user
      end
    end
  end
end
