require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe User do
  def user_from_authorization_service(service_name, signed_in_resource = nil, cta_variant = "navbar_basic")
    auth = OmniAuth.config.mock_auth[service_name]
    Authentication::Authenticator.call(
      auth,
      current_user: signed_in_resource,
      cta_variant: cta_variant,
    )
  end

  def mock_username(provider_name, username)
    case provider_name
    when :apple
      OmniAuth.config.mock_auth[provider_name].info.first_name = username
    when :forem
      OmniAuth.config.mock_auth[provider_name].info.user_nickname = username
    else
      OmniAuth.config.mock_auth[provider_name].info.nickname = username
    end
  end

  def provider_username(service_name)
    auth_payload = OmniAuth.config.mock_auth[service_name]
    provider_class = Authentication::Providers.get!(auth_payload.provider)
    provider_class.new(auth_payload).user_nickname
  end

  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:org, refind: true) { create(:organization) }

  def clear_shared_users
    Users::Setting.delete_all
    Users::NotificationSetting.delete_all
    described_class.delete_all
  end

  # Most User model specs do not exercise profile creation, CarrierWave avatars,
  # or article tags/main images; omit them by default unless explicitly requested.
  def create(name, *traits, **options)
    if name == :user
      options[:profile_image] = nil unless options.key?(:profile_image)
      unless options.key?(:_skip_creating_profile) || traits.include?(:without_profile)
        traits = [:without_profile, *traits]
      end
      return super(:user, *traits, **options)
    end

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  def build(name, *traits, **options)
    if name == :user && !options.key?(:profile_image)
      return super(:user, *traits, profile_image: nil, **options)
    end

    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user article].include?(name)

    super
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ENABLE_REFRESH_SEGMENT_WORKERS").and_return("true")
    allow(SegmentedUserRefreshWorker).to receive(:perform_async)
    allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
  end

  describe "Trackable adoption for DEV → Core sync" do
    before do
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
    end

    around { |ex| with_trackable_events { ex.run } }

    after { FeatureFlag.remove(:dev_core_user_sync) }

    def enable_sync(actor: nil)
      Settings::General.customerio_cdp_enabled = true
      if actor
        FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[actor])
      else
        FeatureFlag.enable(:dev_core_user_sync)
      end
    end

    it "includes the Trackable concern" do
      expect(described_class.included_modules).to include(Trackable)
    end

    it "tracks only its own user id" do
      user = build_stubbed(:user)
      expect(user.trackable_user_ids).to eq([user.id])
    end

    it "ships a curated JSON-safe payload with unsubscribe/footer links and nil mlh_user_id", :aggregate_failures do
      payload = user.trackable_payload

      expect(payload.keys).to contain_exactly(
        "id", "username", "email", "name", "registered_at", "confirmed_at", "email_newsletter",
        "email_digest_periodic", "email_comment_notifications", "email_follower_notifications",
        "email_mention_notifications", "email_unread_notifications", "email_badge_notifications",
        "email_tag_mod_newsletter", "email_community_mod_newsletter",
        "mlh_user_id",
        "signed_up_with_html", "unsubscribe_url", "notification_settings_url"
      )
      expect(payload.keys).to all(be_a(String))
      expect(payload["mlh_user_id"]).to be_nil

      url = payload["unsubscribe_url"]
      token = Rack::Utils.parse_query(URI.parse(url).query)["ut"]
      verified = Rails.application.message_verifier(:unsubscribe).verify(token).with_indifferent_access
      expect(URI.parse(url).path).to eq("/email_subscriptions/unsubscribe")
      expect(verified[:user_id]).to eq(user.id)
      expect(verified[:email_type]).to eq("email_newsletter")
      expect(Time.zone.parse(verified[:expires_at])).to be > Time.current

      # Production sets Rails.application.routes.default_url_options to the protocol alone.
      allow(Rails.application.routes).to receive(:default_url_options).and_return({ protocol: "https" })
      prod_payload = user.trackable_payload
      expect(prod_payload["signed_up_with_html"]).to be_present
      expect(prod_payload["unsubscribe_url"]).to include("/email_subscriptions/unsubscribe?ut=")
      expect(prod_payload["notification_settings_url"]).to end_with("/settings/notifications")
    end

    # Core maps each of these onto its own Customer.io subscription topic, and
    # can only learn the state of an account that never toggles anything from
    # this payload, so all nine consents have to ride along.
    it "seeds every email consent Core mirrors, not just the newsletter and digest" do
      user.notification_setting.update!(email_comment_notifications: false,
                                        email_follower_notifications: false,
                                        email_mention_notifications: true,
                                        email_unread_notifications: false,
                                        email_badge_notifications: true)

      payload = user.reload.trackable_payload

      expect(payload).to include(
        "email_comment_notifications" => false,
        "email_follower_notifications" => false,
        "email_mention_notifications" => true,
        "email_unread_notifications" => false,
        "email_badge_notifications" => true,
      )
    end

    # Customer.io fails the ENTIRE body render of a template that references an
    # event attribute the triggering event does not carry, and fails on the first
    # such reference -- so these three must always be present, even when blank.
    it "always carries the three email footer keys, whatever else is missing" do
      allow(Users::EmailFooterPayload).to receive(:unsubscribe_token).and_raise(StandardError, "boom")

      payload = user.trackable_payload

      expect(payload).to include(
        "signed_up_with_html" => "",
        "unsubscribe_url" => "",
        "notification_settings_url" => "",
      )
    end

    it "points the footer and signed-up-with copy at the user's onboarding subforem", :aggregate_failures do
      subforem = create(:subforem, domain: "onboarding.example.com")
      user = create(:user, onboarding_subforem_id: subforem.id)
      allow(Settings::Community).to receive(:community_name)
        .with(subforem_id: subforem.id).and_return("Onboarding Community")

      payload = user.trackable_payload

      expect(URI.parse(payload["unsubscribe_url"]).host).to eq("onboarding.example.com")
      expect(payload["notification_settings_url"]).to end_with("/settings/notifications")
      expect(payload["signed_up_with_html"]).to include("Onboarding Community")
    end

    it "reflects registration, confirmation, and email consent state in the payload" do
      user.notification_setting.update!(email_newsletter: true, email_digest_periodic: true)
      payload = user.reload.trackable_payload

      expect(payload["registered_at"]).to eq(user.registered_at.iso8601)
      expect(payload["confirmed_at"]).to eq(user.confirmed_at.iso8601)
      expect(payload["email_newsletter"]).to be(true)
      expect(payload["email_digest_periodic"]).to be(true)
    end

    # The two consents are independent: EmailDigest selects on
    # email_digest_periodic alone, so the payload must carry them separately.
    it "carries digest consent independently of newsletter consent" do
      user.notification_setting.update!(email_newsletter: false, email_digest_periodic: true)

      payload = user.reload.trackable_payload

      expect(payload["email_newsletter"]).to be(false)
      expect(payload["email_digest_periodic"]).to be(true)
    end

    it "includes the Core user id from the mlh identity in the payload" do
      omniauth_mock_mlh_payload
      create(:identity, user: user, provider: "mlh", uid: "424242")

      expect(user.trackable_payload["mlh_user_id"]).to eq("424242")
    end

    it "emits user_created on registration when sync is enabled" do
      enable_sync
      create(:user)
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_created", anything, anything, anything)
    end

    it "does not emit when the admin setting is off" do
      Settings::General.customerio_cdp_enabled = false
      FeatureFlag.enable(:dev_core_user_sync)
      create(:user)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
    end

    it "does not emit for a user without the feature flag" do
      Settings::General.customerio_cdp_enabled = true
      create(:user) # flag not enabled
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
    end

    it "emits user_updated when profile_updated_at is touched" do
      enable_sync(actor: user)
      user.touch(:profile_updated_at)
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", anything, anything, anything)
    end

    it "does not emit user_updated for non-profile row changes" do
      enable_sync(actor: user)
      user.update!(last_comment_at: 1.day.ago)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
        .with(anything, "user_updated", anything, anything, anything)
    end

    it "emits user_updated when the email column actually changes" do
      enable_sync(actor: user)
      user.skip_reconfirmation!
      user.update!(email: "new-address@example.com")
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", [user.id], hash_including("email" => "new-address@example.com"), anything)
    end

    # Devise reconfirmable parks the new address in unconfirmed_email; the
    # users.email swap only lands when the user confirms, and that save does
    # not touch profile_updated_at — so the email/confirmed_at keys must
    # trigger user_updated on their own.
    it "emits user_updated with the new email when a pending email change is confirmed" do
      enable_sync(actor: user)
      user.update!(email: "pending-address@example.com")
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
        .with(anything, "user_updated", anything, hash_including("email" => "pending-address@example.com"), anything)

      user.confirm
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", [user.id], hash_including("email" => "pending-address@example.com"),
              anything)
    end

    it "emits user_updated when an unconfirmed user confirms their email" do
      user = create(:user, confirmed_at: nil)
      enable_sync(actor: user)
      user.confirm
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", [user.id], hash_including("confirmed_at" => user.confirmed_at.iso8601),
              anything)
    end

    describe "engagement events" do
      # The throttle needs a real cache; the suite default is :null_store.
      before do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      end

      it "emits user_engaged when an activity timestamp advances" do
        enable_sync(actor: user)
        user.touch(:last_comment_at)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_engaged", [user.id],
                hash_including("engaged_at" => user.reload.last_comment_at.iso8601), anything)
      end

      it "throttles repeat activity inside the emit interval" do
        enable_sync(actor: user)
        user.touch(:last_comment_at)
        user.touch(:last_comment_at)
        user.update!(current_sign_in_at: Time.current)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_engaged", anything, anything, anything).once
      end

      it "does not emit user_engaged for spam or suspended users" do
        enable_sync(actor: user)
        described_class.skip_trackable_events { user.add_role(:spam) }
        user.touch(:last_comment_at)
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_engaged", anything, anything, anything)
      end

      it "does not emit user_engaged for non-activity changes" do
        enable_sync(actor: user)
        user.touch(:profile_updated_at)
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_engaged", anything, anything, anything)
      end

      # update_presence! writes via update_column, which bypasses callbacks, so
      # the engagement event has to be emitted explicitly from that path.
      it "emits user_engaged from a presence ping" do
        enable_sync(actor: user)
        user.update_presence!
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_engaged", [user.id],
                hash_including("engaged_at" => user.reload.last_presence_at.iso8601), anything)
      end

      it "throttles repeat presence pings inside the emit interval" do
        enable_sync(actor: user)
        user.update_presence!
        Timecop.travel(2.hours.from_now) { user.update_presence! }
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_engaged", anything, anything, anything).once
      end

      it "does not emit user_engaged from a presence ping for spam or suspended users" do
        enable_sync(actor: user)
        described_class.skip_trackable_events { user.add_role(:spam) }
        user.update_presence!
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_engaged", anything, anything, anything)
      end
    end

    describe "#request_customerio_profile" do
      before do
        omniauth_mock_mlh_payload
        create(:identity, provider: "mlh", user: user, uid: "core-1")
      end

      it "asks Core once per mlh identity and records the request on it" do
        enable_sync(actor: user)
        2.times { user.request_customerio_profile }
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", [user.id], anything, anything).once
        expect(user.identities.find_by(provider: "mlh").customerio_profile_requested_at).to be_present
      end

      it "records without asking for someone already asked under the old cache throttle" do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        Rails.cache.write("customerio_profile_request:#{user.id}", true)
        user.identities.find_by(provider: "mlh").update_columns(updated_at: 31.days.ago)
        enable_sync(actor: user)
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", anything, anything, anything)
        expect(user.identities.find_by(provider: "mlh").customerio_profile_requested_at).to be_present
      end

      it "asks for a link made since the old cache throttle wrote its key" do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        Rails.cache.write("customerio_profile_request:#{user.id}", true)
        enable_sync(actor: user)
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", [user.id], anything, anything).once
      end

      it "asks again when the mlh link is repointed to another Core account" do
        enable_sync(actor: user)
        user.request_customerio_profile
        user.identities.find_by(provider: "mlh").update!(uid: "core-2")
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", [user.id], anything, anything).twice
      end

      it "keeps the claim free while no tracking adapter is active" do
        enable_sync(actor: user)
        allow(Trackable::Registry).to receive(:active_names).and_return([])
        user.request_customerio_profile
        expect(user.identities.find_by(provider: "mlh").customerio_profile_requested_at).to be_nil
      end

      it "asks again for a new mlh link" do
        enable_sync(actor: user)
        user.request_customerio_profile
        user.identities.where(provider: "mlh").destroy_all
        create(:identity, provider: "mlh", user: user, uid: "core-2")
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", [user.id], anything, anything).twice
      end

      it "keeps the claim free while the sync is off for the user" do
        user.request_customerio_profile
        enable_sync(actor: user)
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", [user.id], anything, anything).once
      end

      it "reports a failed enqueue without raising and asks again on the next send" do
        enable_sync(actor: user)
        allow(Trackable::DispatchWorker).to receive(:perform_async).and_raise(Redis::CannotConnectError)
        allow(Rails.error).to receive(:report)
        expect { user.request_customerio_profile }.not_to raise_error
        expect(Rails.error).to have_received(:report).with(an_instance_of(Redis::CannotConnectError))
        expect(user.identities.find_by(provider: "mlh").customerio_profile_requested_at).to be_nil

        allow(Trackable::DispatchWorker).to receive(:perform_async)
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", [user.id], anything, anything).twice
      end

      it "does not ask for spam or suspended users" do
        enable_sync(actor: user)
        described_class.skip_trackable_events { user.add_role(:spam) }
        user.request_customerio_profile
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_customerio_profile_requested", anything, anything, anything)
      end
    end

    it "does not emit any sync events for bot accounts" do
      enable_sync
      create(:user, type_of: :community_bot)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
    end

    it "does not emit user_created for unregistered invited users" do
      enable_sync
      create(:user, registered: false, registered_at: nil)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
    end

    it "emits user_created when an invited user completes registration" do
      user = create(:user, registered: false, registered_at: nil)
      enable_sync(actor: user)
      user.update!(registered: true, registered_at: Time.current)
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_created", [user.id], anything, anything)
    end

    it "does not emit user_destroyed when a synced user is deleted (deletes are out of scope)" do
      enable_sync(actor: user)
      user.destroy!
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
        .with(anything, "user_destroyed", anything, anything, anything)
    end

    describe "moderation role events" do
      before { enable_sync(actor: user) }

      it "emits user_suspended when the suspended role is added" do
        user.add_role(:suspended)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_suspended", [user.id], anything, anything)
      end

      it "emits user_spam_flagged when the spam role is added" do
        user.add_role(:spam)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_spam_flagged", [user.id], anything, anything)
      end

      it "emits user_unsuspended when the suspended role is removed" do
        user.add_role(:suspended)
        user.remove_role(:suspended)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_unsuspended", [user.id], anything, anything)
      end

      it "emits user_spam_unflagged when the spam role is removed" do
        user.add_role(:spam)
        user.remove_role(:spam)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_spam_unflagged", [user.id], anything, anything)
      end

      it "does not emit when adding a role the user already has" do
        user.add_role(:suspended)
        user.add_role(:suspended)
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_suspended", anything, anything, anything).once
      end

      it "does not emit when removing a role the user does not have" do
        user.remove_role(:suspended)
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_unsuspended", anything, anything, anything)
      end

      it "does not emit moderation events for non-moderation roles" do
        user.add_role(:warned)
        user.add_role(:trusted)
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, /user_suspended|user_spam/, anything, anything, anything)
      end

      it "does not emit when the sync gates are off" do
        Settings::General.customerio_cdp_enabled = false
        user.add_role(:suspended)
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_suspended", anything, anything, anything)
      end
    end

    describe "Core trust role events" do
      before { enable_sync(actor: user) }

      def roles_updated_with(roles)
        have_received(:perform_async)
          .with(anything, "user_roles_updated", [user.id], hash_including("dev_roles" => roles), anything)
      end

      it "emits the whole set of trust roles when one is added" do
        user.add_role(:trusted)
        user.add_role(:base_subscriber)

        expect(Trackable::DispatchWorker).to roles_updated_with(%w[trusted])
        expect(Trackable::DispatchWorker).to roles_updated_with(%w[base_subscriber trusted])
      end

      it "emits when a trust role is removed" do
        user.add_role(:community_leader_level_1)
        user.remove_role(:community_leader_level_1)

        expect(Trackable::DispatchWorker).to roles_updated_with([])
      end

      it "emits once for a tag moderator of several tags, when the first is added" do
        user.add_role(:tag_moderator, create(:tag))
        user.add_role(:tag_moderator, create(:tag))

        expect(Trackable::DispatchWorker).to roles_updated_with(%w[tag_moderator]).once
      end

      it "stamps each reading with when it was taken" do
        user.add_role(:base_subscriber)

        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_roles_updated", anything, hash_including("dev_roles_read_at" => String), anything)
      end

      it "emits only once the surrounding transaction commits" do
        described_class.transaction do
          user.add_role(:trusted)
          expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
            .with(anything, "user_roles_updated", anything, anything, anything)
        end

        expect(Trackable::DispatchWorker).to roles_updated_with(%w[trusted])
      end

      it "does not emit a change that rolls back" do
        described_class.transaction do
          user.add_role(:trusted)
          raise ActiveRecord::Rollback
        end

        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_roles_updated", anything, anything, anything)
      end

      it "stamps a reading taken before a revocation earlier than the revocation's, even when it is sent later" do
        user.add_role(:base_subscriber)
        stale = user.core_trust_roles_snapshot
        user.remove_role(:base_subscriber)
        user.track_core_trust_roles!(stale)

        readings = []
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_roles_updated", anything, anything, anything).exactly(3).times do |*args|
            readings << args[3].slice("dev_roles", "dev_roles_read_at")
          end
        revocation, late = readings.last(2)
        expect([revocation["dev_roles"], late["dev_roles"]]).to eq([[], %w[base_subscriber]])
        expect(Time.zone.parse(late["dev_roles_read_at"])).to be < Time.zone.parse(revocation["dev_roles_read_at"])
      end

      it "takes a fresh reading even with the query cache on" do
        first, second = described_class.cache { Array.new(2) { user.core_trust_roles_snapshot.first } }

        expect(second).to be > first
      end

      it "emits nothing when the user is deleted before the change commits" do
        described_class.transaction do
          user.add_role(:trusted)
          user.destroy!
        end

        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_roles_updated", anything, anything, anything)
      end

      it "does not emit for a role the user already has or one Core does not count" do
        user.add_role(:base_subscriber)
        user.add_role(:base_subscriber)
        user.add_role(:warned)
        user.remove_role(:super_moderator)

        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_roles_updated", anything, anything, anything).once
      end
    end
  end

  describe "delegations" do
    it { is_expected.to delegate_method(:admin?).to(:authorizer) }
    it { is_expected.to delegate_method(:any_admin?).to(:authorizer) }
    it { is_expected.to delegate_method(:auditable?).to(:authorizer) }
    it { is_expected.to delegate_method(:banished?).to(:authorizer) }
    it { is_expected.to delegate_method(:comment_suspended?).to(:authorizer) }
    it { is_expected.to delegate_method(:creator?).to(:authorizer) }
    it { is_expected.to delegate_method(:has_trusted_role?).to(:authorizer) }
    it { is_expected.to delegate_method(:podcast_admin_for?).to(:authorizer) }
    it { is_expected.to delegate_method(:restricted_liquid_tag_for?).to(:authorizer) }
    it { is_expected.to delegate_method(:single_resource_admin_for?).to(:authorizer) }
    it { is_expected.to delegate_method(:super_admin?).to(:authorizer) }
    it { is_expected.to delegate_method(:support_admin?).to(:authorizer) }
    it { is_expected.to delegate_method(:suspended?).to(:authorizer) }
    it { is_expected.to delegate_method(:spam?).to(:authorizer) }
    it { is_expected.to delegate_method(:spam_or_suspended?).to(:authorizer) }
    it { is_expected.to delegate_method(:tag_moderator?).to(:authorizer) }
    it { is_expected.to delegate_method(:tech_admin?).to(:authorizer) }
    it { is_expected.to delegate_method(:trusted?).to(:authorizer) }
    it { is_expected.to delegate_method(:user_subscription_tag_available?).to(:authorizer) }
    it { is_expected.to delegate_method(:vomited_on?).to(:authorizer) }
    it { is_expected.to delegate_method(:warned?).to(:authorizer) }
  end

  describe "validations" do
    describe "builtin validations" do
      subject { described_class.new }

      it { is_expected.to have_one(:profile).dependent(:delete) }
      it { is_expected.to have_one(:notification_setting).dependent(:delete) }
      it { is_expected.to have_one(:setting).dependent(:delete) }

      it { is_expected.to have_many(:ahoy_events).class_name("Ahoy::Event").dependent(:delete_all) }
      it { is_expected.to have_many(:ahoy_visits).class_name("Ahoy::Visit").dependent(:delete_all) }
      it { is_expected.to have_many(:api_secrets).dependent(:delete_all) }
      it { is_expected.to have_many(:articles).dependent(:destroy) }
      it { is_expected.to have_many(:audit_logs).dependent(:nullify) }
      it { is_expected.to have_many(:badge_achievements).dependent(:delete_all) }
      it { is_expected.to have_many(:badges).through(:badge_achievements) }
      it { is_expected.to have_many(:collections).dependent(:destroy) }
      it { is_expected.to have_many(:comments).dependent(:destroy) }
      it { is_expected.to have_many(:credits).dependent(:destroy) }
      it { is_expected.to have_many(:discussion_locks).dependent(:delete_all) }
      it { is_expected.to have_many(:billboard_events).dependent(:nullify) }
      it { is_expected.to have_many(:email_authorizations).dependent(:delete_all) }
      it { is_expected.to have_many(:email_messages).class_name("Ahoy::Message").dependent(:destroy) }
      it { is_expected.to have_many(:feed_events).dependent(:nullify) }
      it { is_expected.to have_many(:field_test_memberships).class_name("FieldTest::Membership").dependent(:destroy) }
      it { is_expected.to have_many(:github_repos).dependent(:destroy) }
      it { is_expected.to have_many(:html_variants).dependent(:destroy) }
      it { is_expected.to have_many(:identities).dependent(:delete_all) }
      it { is_expected.to have_many(:identities_enabled) }
      it { is_expected.to have_many(:listings).dependent(:destroy) }
      it { is_expected.to have_many(:mentions).dependent(:delete_all) }
      it { is_expected.to have_many(:notes).dependent(:delete_all) }
      it { is_expected.to have_many(:notification_subscriptions).dependent(:delete_all) }
      it { is_expected.to have_many(:notifications).dependent(:delete_all) }
      it { is_expected.to have_many(:organization_memberships).dependent(:delete_all) }
      it { is_expected.to have_many(:organizations).through(:organization_memberships) }
      it { is_expected.to have_many(:page_views).dependent(:nullify) }
      it { is_expected.to have_many(:podcast_episode_appearances).dependent(:delete_all) }
      it { is_expected.to have_many(:podcast_episodes).through(:podcast_episode_appearances).source(:podcast_episode) }
      it { is_expected.to have_many(:podcast_ownerships).dependent(:delete_all) }
      it { is_expected.to have_many(:podcasts_owned).through(:podcast_ownerships).source(:podcast) }
      it { is_expected.to have_many(:poll_skips).dependent(:delete_all) }
      it { is_expected.to have_many(:poll_votes).dependent(:delete_all) }
      it { is_expected.to have_many(:profile_pins).dependent(:delete_all) }
      it { is_expected.to have_many(:rating_votes).dependent(:nullify) }
      it { is_expected.to have_many(:reactions).dependent(:destroy) }
      it { is_expected.to have_many(:response_templates).dependent(:delete_all) }
      it { is_expected.to have_many(:source_authored_user_subscriptions).dependent(:destroy) }
      it { is_expected.to have_many(:segmented_users).dependent(:destroy) }
      it { is_expected.to have_many(:audience_segments).through(:segmented_users) }
      it { is_expected.to have_many(:subscribed_to_user_subscriptions).dependent(:destroy) }
      it { is_expected.to have_many(:subscribers).dependent(:destroy) }
      it { is_expected.to have_many(:tweets).dependent(:nullify) }
      it { is_expected.to have_many(:languages).dependent(:delete_all) }

      # rubocop:disable RSpec/NamedSubject
      it do
        expect(subject).to have_many(:affected_feedback_messages)
          .class_name("FeedbackMessage")
          .with_foreign_key("affected_id")
          .dependent(:nullify)
      end

      it do
        expect(subject).to have_many(:authored_notes)
          .class_name("Note")
          .with_foreign_key("author_id")
          .dependent(:delete_all)
      end

      it do
        expect(subject).to have_many(:badge_achievements_rewarded)
          .class_name("BadgeAchievement")
          .with_foreign_key("rewarder_id")
          .inverse_of(:rewarder)
          .dependent(:nullify)
      end

      it do
        expect(subject).to have_many(:banished_users)
          .class_name("BanishedUser")
          .with_foreign_key("banished_by_id")
          .inverse_of(:banished_by)
          .dependent(:nullify)
      end

      it do
        expect(subject).to have_many(:blocked_blocks)
          .class_name("UserBlock")
          .with_foreign_key("blocked_id")
          .dependent(:delete_all)
      end

      it do
        expect(subject).to have_many(:blocker_blocks)
          .class_name("UserBlock")
          .with_foreign_key("blocker_id")
          .dependent(:delete_all)
      end

      it do
        expect(subject).to have_many(:created_podcasts)
          .class_name("Podcast")
          .with_foreign_key(:creator_id)
          .dependent(:nullify)
      end

      it do
        expect(subject).to have_many(:offender_feedback_messages)
          .class_name("FeedbackMessage")
          .with_foreign_key(:offender_id)
          .dependent(:nullify)
      end

      it do
        expect(subject).to have_many(:reporter_feedback_messages)
          .class_name("FeedbackMessage")
          .with_foreign_key(:reporter_id)
          .dependent(:nullify)
      end
      # rubocop:enable RSpec/NamedSubject

      it { is_expected.not_to allow_value("AcMe_1%").for(:username) }
      it { is_expected.to allow_value("AcMe_1").for(:username) }

      it { is_expected.to validate_length_of(:email).is_at_most(254).allow_nil }
      it { is_expected.to validate_length_of(:name).is_at_most(100).is_at_least(1) }
      it { is_expected.to validate_length_of(:password).is_at_most(100).is_at_least(8) }
      it { is_expected.to validate_length_of(:username).is_at_most(30).is_at_least(2) }

      it "rejects RFC2047 encoded-words in email with a generic invalid error" do
        invalid_emails = [
          "=?utf-8?q?test=40attacker.com=3e?=@company.com",
          "=?utf-8?q?test=40attacker.com=3e=00?=test@company.com",
          "=?utf-8?q?test=40attacker.com=3e=0A=0D?=test@company.com",
          "=?utf-8?q?test=40attacker.com=3e=3c?=test@company.com",
          "=?utf-8?q?test=40attacker.com=3e=0A=0D?=RCPTTO:test@company.com",
          "user=?utf-8?q?x?=@company.com",
          "user@=?utf-8?q?company.com?=",
          "=?utf-8?Q?test=40attacker.com=3e?=@company.com",
          "=?utf-8?B?dGVzdEBhdHRhY2tlci5jb20+?=@company.com",
        ]

        invalid_emails.each do |email|
          user = build(:user, email: email)

          expect(user).not_to be_valid
          expect(user.errors[:email]).to include("is invalid")
        end
      end

      it "documents that mail decoding changes the recipient shape locally" do
        encoded_word_email = "=?utf-8?q?test=40attacker.com=3e?=@company.com"

        expect(Mail::Encodings.value_decode(encoded_word_email)).to eq("test@attacker.com>@company.com")
      end

      it "preserves nil email behavior" do
        user = build(:user, email: nil)

        expect(user).to be_valid
      end

      it "keeps normal and non-encoded-word email addresses valid" do
        valid_emails = [
          "user@example.com",
          "first.last+tag@example.co.uk",
          "user=?not-complete@example.com",
          "user?utf-8?q?x@example.com",
        ]

        valid_emails.each do |email|
          user = build(:user, email: email)

          expect(user).to be_valid
        end
      end

      it "rejects syntactically malformed email addresses" do
        malformed_emails = [
          "member@example,com",
          '"member@example.com"',
          "user@localhost",
          "user..name@example.com",
        ]

        malformed_emails.each do |email|
          user = build(:user, email: email)

          expect(user).not_to be_valid
          expect(user.errors[:email]).to include("is invalid")
        end
      end

      it "does not invalidate existing persisted accounts with legacy email formats on unrelated updates" do
        user.update_column(:email, "member@example,com")
        user.reload

        expect(user.update(name: "Updated Name")).to be(true)
        expect(user.errors[:email]).to be_empty
      end

      it { is_expected.not_to allow_value("  ").for(:name) }

      it { is_expected.to validate_presence_of(:articles_count) }
      it { is_expected.to validate_presence_of(:badge_achievements_count) }
      it { is_expected.to validate_presence_of(:blocked_by_count) }
      it { is_expected.to validate_presence_of(:blocking_others_count) }
      it { is_expected.to validate_presence_of(:comments_count) }
      it { is_expected.to validate_presence_of(:credits_count) }
      it { is_expected.to validate_presence_of(:following_orgs_count) }
      it { is_expected.to validate_presence_of(:following_tags_count) }
      it { is_expected.to validate_presence_of(:following_users_count) }
      it { is_expected.to validate_presence_of(:rating_votes_count) }
      it { is_expected.to validate_presence_of(:reactions_count) }
      it { is_expected.to validate_presence_of(:sign_in_count) }
      it { is_expected.to validate_presence_of(:spent_credits_count) }
      it { is_expected.to validate_presence_of(:subscribed_to_user_subscriptions_count) }

      # rubocop:disable RSpec/NestedGroups
      context "when evaluating the custom error message for username uniqueness" do
        subject { create(:user, username: "test_user_123") }

        it { is_expected.to validate_uniqueness_of(:username).with_message("has already been taken").case_insensitive }
      end

      context "when validating provider username uniqueness" do
        subject { user }

        Authentication::Providers.username_fields.each do |username_field|
          it { is_expected.to validate_uniqueness_of(username_field).allow_nil }
        end
      end
      # rubocop:enable RSpec/NestedGroups
    end

    it "renders custom error message with value of taken username" do
      create(:user, username: "test_user_123")
      same_username = build(:user, username: "test_user_123")
      expect(same_username).not_to be_valid
      expect(same_username.errors[:username].to_s).to include("has already been taken")
    end

    it "validates username against reserved words" do
      user = build(:user, username: "readinglist")
      expect(user).not_to be_valid
      expect(user.errors[:username].to_s).to include("reserved")
    end

    %w[
      auth forgot-password forgot_password log-in log-out log_in log_out login logout
      oauth password passwords register registration reset-password reset_password
      sign-in sign-out sign-up sign_in sign_out sign_up signin signout signup sso support
    ].each do |username|
      it "reserves the protected username #{username}" do
        user = build(:user, username: username)

        expect(user).not_to be_valid
        expect(user.errors[:username]).to include("is reserved")
      end
    end

    it "reserves protected usernames after case normalization" do
      user = build(:user, username: "LoGiN")

      expect(user).not_to be_valid
      expect(user.errors[:username]).to include("is reserved")
    end

    it "rejects changing an existing username to a protected term" do
      expect(user.update(username: "signup")).to be(false)
      expect(user.errors[:username]).to include("is reserved")
    end

    it "allows unrelated updates for existing accounts with protected usernames" do
      user.update_column(:username, "login")
      user.reload

      expect(user.update(name: "Updated Name")).to be(true)
      expect(user.errors[:username]).to be_empty
    end

    it "allows usernames that only contain a protected term" do
      user = build(:user, username: "login_helper")

      expect(user).to be_valid
    end

    it "takes organization slug into account" do
      create(:organization, slug: "lightalloy")
      user = build(:user, username: "lightalloy")
      expect(user).not_to be_valid
      expect(user.errors[:username].to_s).to include("taken")
    end

    it "takes podcast slug into account" do
      create(:podcast, slug: "lightpodcast")
      user = build(:user, username: "lightpodcast")
      expect(user).not_to be_valid
      expect(user.errors[:username].to_s).to include("taken")
    end

    it "takes page slug into account" do
      create(:page, slug: "page_yo")
      user = build(:user, username: "page_yo")
      expect(user).not_to be_valid
      expect(user.errors[:username].to_s).to include("taken")
    end

    it "validates can_send_confirmation_email for existing user" do
      limiter = RateLimitChecker.new(user)
      allow(user).to receive(:rate_limiter).and_return(limiter)
      allow(limiter).to receive(:limit_by_action).and_return(true)
      allow(limiter).to receive(:track_limit_by_action)
      user.update(email: "new_email@yo.com")

      expect(user).not_to be_valid
      expect(user.errors[:email].to_s).to include("confirmation could not be sent. Rate limit reached")
      expect(limiter).to have_received(:track_limit_by_action).with(:send_email_confirmation).twice
    end

    it "validates update_rate_limit for existing user" do
      limiter = RateLimitChecker.new(user)
      allow(user).to receive(:rate_limiter).and_return(limiter)
      allow(limiter).to receive(:limit_by_action).and_return(true)
      allow(limiter).to receive(:track_limit_by_action)
      user.update(articles_count: 5)

      expect(user).not_to be_valid
      expect(user.errors[:base].to_s).to include("could not be saved. Rate limit reached")
      expect(limiter).to have_received(:track_limit_by_action).with(:user_update).twice
    end
  end

  context "when callbacks are triggered before validation" do
    let(:user) { build(:user) }

    Authentication::Providers.username_fields.each do |username_field|
      describe username_field do
        it "sets #{username_field} to nil if empty" do
          user.assign_attributes(username_field => "")
          user.validate!
          expect(user.attributes[username_field.to_s]).to be_nil
        end

        it "does not change a valid name" do
          user.assign_attributes(username_field => "hello")
          user.validate!
          expect(user.attributes[username_field.to_s]).to eq("hello")
        end
      end
    end

    describe "#email" do
      it "sets email to nil if empty" do
        user.email = ""
        user.validate!
        expect(user.email).to be_nil
      end

      it "does not change a valid name" do
        user.email = "anna@example.com"
        user.validate!
        expect(user.email).to eq("anna@example.com")
      end
    end

    describe "#username" do
      it "receives a generated username if none is given" do
        user.username = ""
        user.validate!
        expect(user.username).not_to be_blank
      end

      it "is not valid if generate_username returns nil" do
        user.username = ""
        allow(user).to receive(:generate_username).and_return(nil)
        expect(user).not_to be_valid
      end

      it "does not allow to change to a username that is taken" do
        user.username = other_user.username
        expect(user).not_to be_valid
      end

      it "does not allow to change to a username that is taken by an organization" do
        user.username = create(:organization).slug
        expect(user).not_to be_valid
      end
    end
  end

  context "when callbacks are triggered before and after create" do
    let(:user) { create(:user, email: nil) }

    describe "#send_welcome_notification" do
      let(:mascot_account) { other_user }
      let!(:set_up_profile_broadcast) { create(:set_up_profile_broadcast) }

      before do
        allow(described_class).to receive(:mascot_account).and_return(mascot_account)
      end

      it "sends a setup welcome notification when an active broadcast exists" do
        new_user = nil
        sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
          new_user = create(:user)
        end
        expect(new_user.reload.notifications.count).to eq(1)
        expect(new_user.reload.notifications.first.notifiable).to eq(set_up_profile_broadcast)
      end

      it "does not send a setup welcome notification without an active broadcast" do
        set_up_profile_broadcast.update!(active: false)
        new_user = nil
        sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
          new_user = create(:user)
        end
        expect(new_user.reload.notifications.count).to eq(0)
      end
    end

    it "refreshes user segments" do
      expect(user).to be_persisted
      expect(SegmentedUserRefreshWorker).not_to have_received(:perform_async)
      user.update name: "New Name Here"
      expect(SegmentedUserRefreshWorker).to have_received(:perform_async).with(user.id)
    end
  end

  context "when callbacks are triggered after commit" do
    describe "subscribing to mailchimp newsletter" do
      let(:user) { build(:user) }

      it "enqueues SubscribeToMailchimpNewsletterWorker" do
        sidekiq_assert_enqueued_with(job: Users::SubscribeToMailchimpNewsletterWorker, args: user.id) do
          user.save
        end
      end

      it "does not enqueue without an email" do
        sidekiq_assert_no_enqueued_jobs(only: Users::SubscribeToMailchimpNewsletterWorker) do
          user.update(email: "")
        end
      end

      it "does not enqueue with an unconfirmed email" do
        sidekiq_assert_no_enqueued_jobs(only: Users::SubscribeToMailchimpNewsletterWorker) do
          user.update(unconfirmed_email: "bob@bob.com", confirmation_sent_at: Time.current)
        end
      end

      it "does not enqueue with a non-registered user" do
        sidekiq_assert_no_enqueued_jobs(only: Users::SubscribeToMailchimpNewsletterWorker) do
          user.update(registered: false)
        end
      end

      it "does not enqueue if Mailchimp is not enabled" do
        allow(Settings::General).to receive(:mailchimp_api_key).and_return(nil)
        sidekiq_assert_no_enqueued_jobs(only: Users::SubscribeToMailchimpNewsletterWorker) do
          user.update(email: "something@real.com")
        end
      end

      it "does not enqueue when the email address or subscription status has not changed" do
        # The trait replaces the method with a dummy, but we need the actual method for this test.
        user = described_class.find(create(:user, :ignore_mailchimp_subscribe_callback).id)

        sidekiq_assert_no_enqueued_jobs(only: Users::SubscribeToMailchimpNewsletterWorker) do
          user.update(credits_count: 100)
        end
      end
    end
  end

  context "when a new role is added" do
    let(:without_role) { create(:user, roles: []) }

    it "refreshes user segments" do
      without_role.add_role :trusted
      expect(SegmentedUserRefreshWorker).to have_received(:perform_async).with(without_role.id)
    end
  end

  describe "user registration" do
    before do
      omniauth_mock_providers_payload
      Authentication::Providers.available.each do |provider_name|
        OmniAuth.config.mock_auth[provider_name] = OmniAuth.config.mock_auth[provider_name].deep_dup
      end
    end

    def candidate_for_provider(provider_name)
      provider_class = Authentication::Providers.get!(OmniAuth.config.mock_auth[provider_name].provider)
      attrs = provider_class.new(OmniAuth.config.mock_auth[provider_name]).new_user_data
      described_class.new(attrs.merge(encrypted_password: "hashed-test-password")).tap(&:validate)
    end

    it "links by email, preserves returning CTA, disambiguates taken usernames, and sets registration fields",
       :aggregate_failures do
      auth = OmniAuth.config.mock_auth[:github]
      auth.uid = "gh-link-uid"
      auth.info.email = user.email
      expect(user_from_authorization_service(:github).id).to eq(user.id)

      other_user.update_column(:signup_cta_variant, nil)
      auth.uid = "gh-returning-uid"
      auth.info.email = other_user.email
      expect(user_from_authorization_service(:github, other_user, "hey-hey-hey").signup_cta_variant).to be_nil

      auth.uid = "gh-taken-uid"
      auth.info.email = "taken-oauth@example.com"
      auth.info.nickname = user.username
      taken_user = user_from_authorization_service(:github)
      expect(taken_user).to be_persisted
      expect(taken_user.username).not_to eq(user.username)

      auth.uid = "gh-fresh-uid"
      auth.info.email = "fresh-oauth@example.com"
      mock_username(:github, "valid_username")
      new_user = user_from_authorization_service(:github, nil, "hey-hey-hey")
      expect(new_user).to have_attributes(
        signup_cta_variant: "hey-hey-hey", registered_at: be_present, username: "valid_username",
      )
      identity = new_user.identities.last
      expect(identity.auth_data_dump.provider).to eq(identity.provider)
    end

    it "derives, sanitizes, and disambiguates usernames for every provider", :aggregate_failures do
      allow(Images::ProfileImageGenerator).to receive(:call).and_return(nil)
      username_cases = {
        "valid_username" => { apple: /\Avalid_username_[a-z]+\z/, facebook: /fname_lname_\S*\z/,
                              google_oauth2: "fname_lname", mlh: "mlh", default: "valid_username" },
        "invalid.username" => { apple: /\Ainvalidusername_[a-z]+\z/, facebook: /fname_lname_\S*\z/,
                                google_oauth2: "fname_lname", mlh: "mlh", default: "invalidusername" }
      }

      Authentication::Providers.available.each do |provider_name|
        OmniAuth.config.mock_auth[provider_name].info.merge!(
          nickname: user.username, first_name: user.username, user_nickname: user.username,
        )
        taken_candidate = candidate_for_provider(provider_name)
        expect(taken_candidate).to be_valid
        expect(taken_candidate.username).not_to eq(user.username)

        username_cases.each do |input, expectations|
          mock_username(provider_name, input)
          candidate = candidate_for_provider(provider_name)
          expect(candidate).to be_valid
          expected = expectations.fetch(provider_name, expectations[:default])
          expect(candidate.username).to(expected.is_a?(Regexp) ? match(expected) : eq(expected))
        end
      end
    end

    it "does not allow previously banished users to sign up again for any provider", :aggregate_failures do
      allow(Images::ProfileImageGenerator).to receive(:call).and_return(nil)

      Authentication::Providers.available.each do |provider_name|
        mock_username(provider_name, "SpammyMcSpamface")
        banished = create(:banished_user, username: provider_username(provider_name))
        candidate = candidate_for_provider(provider_name)
        expect(candidate).not_to be_valid
        expect(candidate.errors.full_messages).to include("Username has been banished.")
        banished.destroy!
      end

      mock_username(:github, "SpammyMcSpamface")
      create(:banished_user, username: provider_username(:github))
      expect do
        user_from_authorization_service(:github, nil, "navbar_basic")
      end.to raise_error(ActiveRecord::RecordInvalid, /Username has been banished./)
    end

    it "blocks pre-PR banished Google users whose display names had extra spaces or punctuation" do
      OmniAuth.config.mock_auth[:google_oauth2].info.name = "Ada Mary-Jane"
      legacy_banished_username = provider_username(:google_oauth2).downcase.gsub(/[^0-9a-z_]/, "")
      create(:banished_user, username: legacy_banished_username)

      expect do
        user_from_authorization_service(:google_oauth2, nil, "navbar_basic")
      end.to raise_error(ActiveRecord::RecordInvalid, /Username has been banished./)
    end

    %i[apple google_oauth2].each do |provider_name|
      it "blocks deleted suspended #{provider_name} accounts from re-registering" do
        new_user = user_from_authorization_service(provider_name)
        new_user.add_role(:suspended)
        Users::Delete.call(new_user)

        expect do
          user_from_authorization_service(provider_name)
        end.to raise_error(Authentication::Errors::PreviouslySuspended)
      end
    end

    it "assigns multiple identities to the same user", :aggregate_failures do
      providers = Authentication::Providers.available

      users = []
      Authentication::Providers.available.each do |provider_name|
        OmniAuth.config.mock_auth[provider_name].info.email = "multi-identity@example.com"

        users.append(user_from_authorization_service(provider_name))
      end

      expect(users.uniq.first.identities.count).to eq(providers.length)
    end
  end

  it "does not allow an existing user to change their name to a banished one" do
    banished_name = "SpammyMcSpamface"
    create(:banished_user, username: banished_name)

    user.update(username: banished_name)
    expect(user.errors.full_messages).to include("Username has been banished.")
  end

  it "allows an existing user to change their username when a linked provider username is banished" do
    banished_name = "alice"
    user = create(:user, github_username: banished_name, apple_username: banished_name)
    create(:banished_user, username: banished_name)

    expect(user.update(username: "clean_new_handle")).to be(true)
    expect(user.reload.username).to eq("clean_new_handle")
  end

  describe "#follow and #all_follows" do
    it "follows users" do
      expect do
        user.follow(create(:user))
      end.to change(user.all_follows, :size).by(1)
    end
  end

  describe "spam" do
    it "delegates spam handling to Spam::Handler.handle_user!" do
      allow(Spam::Handler).to receive(:handle_user!).with(user: user).and_call_original

      user.save
    end
  end

  describe "#suspended?" do
    subject { user.suspended? }

    context "with suspended role" do
      before do
        user.add_role(:suspended)
      end

      it { is_expected.to be true }
    end

    it { is_expected.to be false }
  end

  describe "#comment_suspended?" do
    subject { user.comment_suspended? }

    context "with comment_suspended role" do
      before do
        user.add_role(:comment_suspended)
      end

      it { is_expected.to be true }
    end

    it { is_expected.to be false }
  end

  describe "#moderator_for_tags" do
    let(:tags) { create_list(:tag, 2) }

    it "lists tags user moderates" do
      user.add_role(:tag_moderator, tags.first)

      expect(user.moderator_for_tags).to include(tags.first.name)
      expect(user.moderator_for_tags).not_to include(tags.last.name)
    end

    it "returns empty array if no tags moderated" do
      expect(user.moderator_for_tags).to be_empty
    end

    it "skips the cache when loaded roles hold no Tag-scoped tag_moderator role" do
      user.add_role(:trusted)
      user.add_role(:tag_moderator) # global, not Tag-scoped: not counted by the uncached query
      allow(Rails.cache).to receive(:fetch).and_call_original
      loaded = described_class.includes(:roles).find(user.id)

      expect(loaded.moderator_for_tags).to eq([]).and eq(loaded.moderator_for_tags_not_cached)
      expect(Rails.cache).not_to have_received(:fetch).with("user-#{user.id}/moderator_for_tags", anything)
    end

    it "still lists moderated tags when roles are loaded" do
      user.add_role(:tag_moderator, tags.first)
      loaded = described_class.includes(:roles).find(user.id)

      expect(loaded.moderator_for_tags).to eq([tags.first.name])
    end
  end

  describe "#moderator_for_subforems" do
    it "skips the cache when loaded roles hold no Subforem-scoped subforem_moderator role" do
      user.add_role(:trusted)
      allow(Rails.cache).to receive(:fetch).and_call_original
      loaded = described_class.includes(:roles).find(user.id)

      expect(loaded.moderator_for_subforems).to eq([]).and eq(loaded.moderator_for_subforems_not_cached)
      expect(Rails.cache).not_to have_received(:fetch).with("user-#{user.id}/moderator_for_subforems", anything)
    end

    it "still lists moderated subforems when roles are loaded" do
      subforem = create(:subforem, domain: "mods.example.com")
      user.add_role(:subforem_moderator, subforem)
      allow(Subforem).to receive(:cached_default_id).and_return(subforem.id)
      loaded = described_class.includes(:roles).find(user.id)

      expect(loaded.moderator_for_subforems).to eq(["mods.example.com"])
    end
  end

  describe "#moderator_for_tags_not_cached" do
    let(:tags) { create_list(:tag, 3) }

    it "matches rolify's with_role tag names without joining every tag" do
      user.add_role(:tag_moderator, tags.first)
      user.add_role(:tag_moderator, tags.second)
      user.add_role(:trusted, tags.last)
      other_user.add_role(:tag_moderator, tags.last)

      expect(user.moderator_for_tags_not_cached).to contain_exactly(tags.first.name, tags.second.name)
      expect(user.moderator_for_tags_not_cached)
        .to match_array(Tag.with_role(:tag_moderator, user).pluck(:name))
    end

    it "returns every tag name when the user holds a class-wide tag_moderator role" do
      tags
      user.add_role(:tag_moderator, Tag)

      expect(user.moderator_for_tags_not_cached).to match_array(Tag.pluck(:name))
    end
  end

  describe "#followed_articles" do
    let!(:another_user) { other_user }
    let!(:articles) { create_list(:article, 2, user: another_user) }

    before do
      user.follow(another_user)
    end

    it "returns all articles following" do
      expect(user.followed_articles.size).to eq(articles.size)
    end

    it "returns segment of articles if limit is passed" do
      expect(user.followed_articles.limit(1).size).to eq(articles.size - 1)
    end
  end

  describe "#good_standing_followers_count" do
    let!(:good_user) { other_user }
    let!(:suspended_user) { create(:user, :suspended) }
    let!(:spam_user) { create(:user, :spam) }

    before do
      good_user.follow(user)
      suspended_user.follow(user)
      spam_user.follow(user)
    end

    it "caches the count of non-suspended/non-spam followers using follower_id and counts multi-role followers once",
       :aggregate_failures do
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("COUNT(") }

      allow(Rails.cache).to receive(:fetch).and_call_original
      allow(Rails.cache).to receive(:fetch).with("#{user.cache_key_with_version}/good_standing_followers_count",
                                                 expires_in: 24.hours).and_call_original

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(user.good_standing_followers_count).to eq(1)
      end

      expect(Rails.cache).to have_received(:fetch).with("#{user.cache_key_with_version}/good_standing_followers_count",
                                                        expires_in: 24.hours)
      expect(queries).to include(a_string_including('COUNT("follows"."follower_id")'))

      create(:user, :trusted, :tag_moderator).follow(user)
      expect(user.good_standing_followers_count).to eq(2)
    end
  end

  describe "theming properties" do
    before do
      allow(Settings::UserExperience).to receive(:default_font).and_return("sans-serif")
    end

    it "creates proper body class with defaults" do
      classes = %W[
        light-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(classes)
    end

    it "creates proper body class with sans serif config" do
      user.setting.config_font = "sans_serif"

      classes = %W[
        light-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(classes)
    end

    it "creates proper body class with open dyslexic config" do
      user.setting.config_font = "open_dyslexic"

      classes = %W[
        light-theme open-dyslexic-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(classes)
    end

    it "creates proper body class with dark theme" do
      user.setting.config_theme = "dark_theme"

      classes = %W[
        dark-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header ten-x-hacker-theme
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(classes)
    end
  end

  describe "#set_initial_roles!" do
    it "adds creator roles if waiting on first user" do
      clear_shared_users
      allow(Settings::General).to receive(:waiting_on_first_user).and_return(true)

      user = create(:user)
      user.set_initial_roles!

      expect(user).to be_creator
      expect(user).to be_super_admin
      expect(user).to be_trusted
      expect(user).not_to be_limited
    end

    it "does not add creator roles from a stale first_user value once the grant is claimed", :aggregate_failures do
      clear_shared_users
      first = create(:user)
      first.set_initial_roles!(first_user: true)
      second = create(:user)
      second.set_initial_roles!(first_user: true)

      expect(first).to be_super_admin
      expect(second).not_to be_creator
      expect(second).not_to be_super_admin
      expect(second).not_to be_trusted
    end

    it "does not add any roles if not waiting on first user" do
      user = create(:user)
      user.set_initial_roles!

      expect(user).not_to be_creator
      expect(user).not_to be_super_admin
      expect(user).not_to be_trusted
      expect(user).not_to be_limited
    end

    it "adds the limited role to a new user if the new user status setting is limited" do
      allow(Settings::Authentication).to receive(:new_user_status).and_return("limited")

      user = create(:user)
      user.set_initial_roles!

      expect(user).not_to be_creator
      expect(user).not_to be_super_admin
      expect(user).not_to be_trusted
      expect(user).to be_limited
    end

    it "does not change any roles if the user is not a new user" do
      create(:user, :trusted, email: "trusted-user@forem.test")

      # Now considered an already existing record to ActiveRecord
      user = described_class.find_by(email: "trusted-user@forem.test")
      expect(UserRole.count).to eq(1)

      expect { user.set_initial_roles! }.not_to change(UserRole, :count)
      expect(user).to be_trusted
    end

    it "does not change any roles if the user is not valid" do
      user = create(:user, :tag_moderator)
      expect(UserRole.count).to eq(1)

      user.username = ""
      expect { user.set_initial_roles! }.not_to change(UserRole, :count)
      expect(user).to be_tag_moderator
    end

    it "does nothing if the user has not been persisted" do
      user = build(:user)
      expect(UserRole.count).to eq(0)

      expect { user.set_initial_roles! }.not_to change(UserRole, :count)
    end
  end

  describe "#author_trust_score" do
    it "returns 0 for score < 25" do
      expect(build_stubbed(:user, score: 10).author_trust_score).to eq(0)
    end

    it "returns 1 for score between 25 and 74" do
      expect(build_stubbed(:user, score: 50).author_trust_score).to eq(1)
    end

    it "returns 2 for score between 75 and 174" do
      expect(build_stubbed(:user, score: 100).author_trust_score).to eq(2)
    end

    it "returns 3 for score between 175 and 299" do
      expect(build_stubbed(:user, score: 200).author_trust_score).to eq(3)
    end

    it "returns 4 for score >= 300" do
      expect(build_stubbed(:user, score: 350).author_trust_score).to eq(4)
    end
  end

  describe "#calculate_score" do
    it "calculates a score" do
      user.update_column(:badge_achievements_count, 3)

      user.calculate_score
      expect(user.score).to eq(30)
    end

    it "calculates a score of -500 if spam" do
      user.add_role(:spam)
      user.update_column(:badge_achievements_count, 3)

      user.calculate_score
      expect(user.score).to eq(-470)
    end

    it "calculates a score of -500 if suspended" do
      user.add_role(:suspended)
      user.update_column(:badge_achievements_count, 3)

      user.calculate_score
      expect(user.score).to eq(-470)
    end

    it "syncs base_email_eligible! after calculating score" do
      user.update!(email: "test@example.com", registered: true)
      user.notification_setting.update!(email_newsletter: true)
      expect(user.base_email_eligible).to be(true)

      user.add_role(:spam)
      user.calculate_score

      expect(user.base_email_eligible).to be(false)
    end
  end

  describe "spam role article rescoring" do
    it "enqueues a score recalculation for each published article when the spam role is added" do
      published = create(:article, user: user, published: true)
      draft = create(:article, user: user, published: false)
      Articles::ScoreCalcWorker.jobs.clear

      user.add_role(:spam)

      enqueued_ids = Articles::ScoreCalcWorker.jobs.map { |job| job["args"].first }
      expect(enqueued_ids).to include(published.id)
      expect(enqueued_ids).not_to include(draft.id)
    end

    it "drops published article scores below the index minimum once the spam role is added" do
      article = create(:article, user: user, published: true)
      article.update_columns(score: 50)

      sidekiq_perform_enqueued_jobs(only: Articles::ScoreCalcWorker) { user.add_role(:spam) }

      expect(article.reload.score).to be < Settings::UserExperience.index_minimum_score
    end
  end

  describe "cache counts" do
    it "has an accurate tag follow count" do
      tag = create(:tag)
      user.follow(tag)
      expect(user.reload.following_tags_count).to eq(1)
    end

    it "has an accurate user follow count" do
      user.follow(other_user)
      expect(user.reload.following_users_count).to eq(1)
    end

    it "has an accurate organization follow count" do
      user.follow(org)
      expect(user.reload.following_orgs_count).to eq(1)
    end

    it "returns cached ids of published articles that have been saved to their readinglist" do
      article = create(:article, user: other_user)
      article2 = create(:article, user: other_user)
      article3 = create(:article, user: other_user)

      create(:reading_reaction, user: user, reactable: article)
      create(:reading_reaction, user: user, reactable: article2)
      create(:reading_reaction, user: user, reactable: article3)

      Articles::Unpublish.call(article2.user, article2)

      reaction_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        reaction_queries << payload[:sql] if payload[:sql].include?('FROM "reactions"')
      end

      result = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        result = user.cached_reading_list_article_ids
      end

      expect(result).to eq([article3.id, article.id])
      expect(reaction_queries.size).to eq(1)
      expect(reaction_queries.first).to include('SELECT "reactions"."reactable_id" FROM "reactions"')
      expect(reaction_queries.first).to include("reactions.created_at + INTERVAL '0 seconds' DESC")
    end

    it "uses user_activity.alltime_reading_list_articles if present before falling back to Reaction query" do
      create(:user_activity, user: user, alltime_reading_list_articles: [101, 102])

      allow(Reaction).to receive(:readinglist_for_user)
      expect(user.cached_reading_list_article_ids).to contain_exactly(101, 102)
      expect(Reaction).not_to have_received(:readinglist_for_user)
    end

    it "limits cached_reading_list_article_ids to at most 1000 items" do
      large_id_list = (1..1005).to_a
      create(:user_activity, user: user, alltime_reading_list_articles: large_id_list)

      expect(user.cached_reading_list_article_ids.length).to eq(1000)
      expect(user.cached_reading_list_article_ids).to eq((1..1000).to_a)
    end

    it "picks only alltime_reading_list_articles without hydrating full user_activities rows" do
      create(:user_activity, user: user, alltime_reading_list_articles: [42])
      fresh_user = described_class.find(user.id)

      queries = []
      callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(fresh_user.cached_reading_list_article_ids).to eq([42])
      end

      ua_queries = queries.grep(/FROM "user_activities"/)
      expect(ua_queries.size).to eq(1)
      expect(ua_queries.first).to include('"user_activities"."alltime_reading_list_articles"')
      expect(ua_queries.first).not_to include('"user_activities".*')
      expect(fresh_user.association(:user_activity)).not_to be_loaded
    end

    it "queries reactions once without hydrating Reaction records and skips articles when empty" do
      queries = []
      callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(user.cached_reading_list_article_ids).to eq([])
      end

      reaction_queries = queries.grep(/FROM "reactions"/)
      expect(reaction_queries.size).to eq(1)
      expect(reaction_queries.first).to include("reactions.created_at + INTERVAL '0 seconds' DESC")
      expect(queries.grep(/FROM "articles"/)).to be_empty
    end

    it "has an accurate agent_sessions_count using counter cache" do
      expect(user.agent_sessions_count).to eq(0)
      create(:agent_session, user: user)
      expect(user.reload.agent_sessions_count).to eq(1)
      create(:agent_session, user: user)
      expect(user.reload.agent_sessions_count).to eq(2)
      user.agent_sessions.last.destroy
      expect(user.reload.agent_sessions_count).to eq(1)
    end
  end

  describe "#org_admin?" do
    it "recognizes an org admin" do
      create(:organization_membership, user: user, organization: org, type_of_user: "admin")
      expect(user.org_admin?(org)).to be(true)
    end

    it "forbids an incorrect org admin" do
      other_org = create(:organization)
      create(:organization_membership, user: user, organization: org, type_of_user: "admin")
      expect(user.org_admin?(other_org)).to be(false)
      expect(other_user.org_admin?(org)).to be(false)
    end

    it "returns false if nil is given" do
      expect(user.org_admin?(nil)).to be(false)
    end
  end

  describe "#enough_credits?" do
    it "returns false if the user has less unspent credits than neeed" do
      expect(user.enough_credits?(1)).to be(false)
    end

    it "returns true if the user has the exact amount of unspent credits" do
      create(:credit, user: user, spent: false)
      expect(user.enough_credits?(1)).to be(true)
    end

    it "returns true if the user has more unspent credits than needed" do
      create_list(:credit, 2, user: user, spent: false)
      expect(user.enough_credits?(1)).to be(true)
    end
  end

  describe "#update_presence!" do
    context "when last_presence_at is nil" do
      it "updates last_presence_at to current time" do
        user.update_column(:last_presence_at, nil)
        expect { user.update_presence! }.to change(user, :last_presence_at)
      end
    end

    context "when last_presence_at is more than 1 hour ago" do
      it "updates last_presence_at to current time" do
        user.update_column(:last_presence_at, 2.hours.ago)
        expect { user.update_presence! }.to change(user, :last_presence_at)
      end
    end

    context "when last_presence_at is less than 1 hour ago" do
      it "does not update last_presence_at" do
        user.update_column(:last_presence_at, 30.minutes.ago)
        expect { user.update_presence! }.not_to change(user, :last_presence_at)
      end
    end
  end

  describe "#receives_follower_email_notifications?" do
    it "returns false if user has no email" do
      user.assign_attributes(email: nil)
      expect(user.receives_follower_email_notifications?).to be(false)
    end

    it "returns false if user opted out from follower notifications" do
      user.notification_setting.update(email_follower_notifications: false)
      expect(user.receives_follower_email_notifications?).to be(false)
    end

    it "returns true if user opted in from follower notifications and has an email" do
      user.notification_setting.update(email_follower_notifications: true)
      expect(user.receives_follower_email_notifications?).to be(true)
    end
  end

  describe ".staff_account" do
    before { RequestStore.clear! }
    after { RequestStore.clear! }

    it "returns nil without querying User if staff_user_id is not configured" do
      allow(Settings::Community).to receive(:staff_user_id).and_return(nil)
      allow(described_class).to receive(:find_by)

      expect(described_class.staff_account).to be_nil
      expect(described_class).not_to have_received(:find_by)
    end

    it "returns the user and memoizes the lookup in RequestStore if the account exists" do
      allow(Settings::Community).to receive(:staff_user_id).and_return(user.id)
      allow(described_class).to receive(:find_by).with(id: user.id).and_call_original

      expect(described_class.staff_account).to eq(user)
      expect(described_class.staff_account).to eq(user)
      expect(described_class).to have_received(:find_by).with(id: user.id).once
    end
  end

  describe "#cached_role_names" do
    it "uses preloaded roles in memory without reading Rails.cache when roles are loaded" do
      user.add_role(:base_subscriber)
      loaded_user = described_class.includes(:roles).find(user.id)
      allow(Rails.cache).to receive(:fetch)

      expect(loaded_user.cached_role_names).to include("base_subscriber")
      expect(Rails.cache).not_to have_received(:fetch)
    end

    it "memoizes role names when Rails.cache is NullStore and invalidates on role change or reload" do
      unloaded_user = described_class.find(user.id)
      allow(Rails.cache).to receive(:fetch).and_call_original

      expect(unloaded_user.cached_role_names).to eq([])
      expect(unloaded_user.cached_role_names).to eq([])
      expect(Rails.cache).to have_received(:fetch).once

      unloaded_user.add_role(:base_subscriber)
      expect(unloaded_user.cached_role_names).to include("base_subscriber")

      unloaded_user.reload
      expect(unloaded_user.cached_role_names).to include("base_subscriber")
    end
  end

  describe ".mascot_account" do
    it "returns nil if the account does not exist" do
      expect(described_class.mascot_account).to be_nil
    end

    it "returns the user if the account exists" do
      allow(Settings::General).to receive(:mascot_user_id).and_return(user.id)

      expect(described_class.mascot_account).to eq(user)
    end
  end

  describe "#authenticated_through?" do
    let(:provider) { Authentication::Providers.available.first }

    before { omniauth_mock_providers_payload }

    it "returns false if provider is not known" do
      expect(build_stubbed(:user).authenticated_through?(:unknown)).to be(false)
    end

    it "returns false if provider is not enabled" do
      providers = Authentication::Providers.available - [provider]
      allow(Authentication::Providers).to receive(:enabled).and_return(providers)

      expect(build_stubbed(:user).authenticated_through?(provider)).to be(false)
    end

    it "returns false if the user has no related identity" do
      expect(user.authenticated_through?(provider)).to be(false)
    end

    it "returns true if the user has related identity" do
      user = create(:user, :with_identity, identities: [provider])
      expect(user.authenticated_through?(provider)).to be(true)
    end
  end

  describe "#authenticated_with_all_providers?" do
    let(:provider) { (Authentication::Providers.available - [:apple]).first }

    before { omniauth_mock_providers_payload }

    it "returns false if the user has no related identity" do
      expect(user.authenticated_with_all_providers?).to be(false)
    end

    it "returns false if the user is missing any of the identities" do
      providers = Authentication::Providers.available - [provider]
      user = create(:user, :with_identity, identities: providers)

      expect(user.authenticated_with_all_providers?).to be(false)
    end

    it "returns true if the user has all the enabled providers" do
      allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)

      user = create(:user, :with_identity)

      expect(user.authenticated_with_all_providers?).to be(true)
    end
  end

  describe "profiles" do
    it "automatically creates a profile for new users", :aggregate_failures do
      user = create(:user, _skip_creating_profile: false)
      expect(user.profile).to be_present
      expect(user.profile).to respond_to(:location)
    end
  end

  describe "#last_activity" do
    it "determines a user's last activity" do
      Timecop.freeze do
        user = create(:user, last_comment_at: 1.minute.ago)
        expect(user.last_activity).to eq(Time.zone.now)
      end
    end
  end

  describe ".recently_active" do
    let(:early) { build(:user) }
    let(:later) { build(:user) }

    before do
      Timecop.travel(1.minute.from_now) do
        later.save!
      end

      Timecop.travel(5.days.ago) do
        early.save!
      end
    end

    it "returns the most recently updated" do
      results = described_class.recently_active(1)
      expect(results).to contain_exactly(later)
    end
  end

  describe "#currently_following_tags" do
    before do
      allow(Tag).to receive(:followed_by)
    end

    it "calls Tag.followed_by" do
      user.currently_following_tags
      expect(Tag).to have_received(:followed_by).with(user)
    end
  end

  describe "#has_no_published_content?" do
    it "returns true if the user has no published articles or comments" do
      create(:article, user_id: user.id, published: false, published_at: Date.tomorrow)
      expect(user.has_no_published_content?).to be(true)
    end

    it "returns false if the user has any published articles or comments" do
      create(:article, user_id: user.id, published: true)
      expect(user.has_no_published_content?).to be(false)
    end
  end

  describe ".above_average and .average_x_count" do
    context "when there are not yet any articles with score above 0" do
      before { clear_shared_users }

      it "works as expected" do
        expect(described_class.average_articles_count).to be_within(0.1).of(0.0)
        expect(described_class.average_comments_count).to be_within(0.1).of(0.0)
        users = described_class.above_average
        expect(users.pluck(:articles_count)).to eq([])
        expect(users.pluck(:comments_count)).to eq([])
      end
    end

    context "when there are users with articles_count" do
      before do
        create(:user, articles_count: 10)
        create(:user, articles_count: 6)
        create(:user, articles_count: 4)
        create(:user, articles_count: 1)
        # averages 5.25
      end

      it "works as expected" do
        expect(described_class.average_articles_count).to be_within(0.1).of(5.25)
        articles = described_class.above_average
        expect(articles.pluck(:articles_count)).to contain_exactly(10, 6)
      end
    end

    context "when there are users with comments_count" do
      before do
        create(:user, comments_count: 5)
        create(:user, comments_count: 4)
        create(:user, comments_count: 3)
        create(:user, comments_count: 2)
        # averages 3.5
      end

      it "works as expected" do
        expect(described_class.average_comments_count).to be_within(0.1).of(3.5)
        articles = described_class.above_average
        # average is decimal but gets floored by the query builder
        expect(articles.pluck(:comments_count)).to contain_exactly(5, 4, 3)
      end
    end
  end

  describe "#generate_social_images" do
    before do
      allow(Images::SocialImageWorker).to receive(:perform_async)
    end

    context "when name or profile_image changes" do
      it "enqueues SocialImageWorker for User even when the user has no articles" do
        user.update!(name: "New name for this user!")
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(user.id, "User")
      end
    end

    context "when only username changes" do
      it "enqueues SocialImageWorker for Profile so only the profile card regenerates" do
        user_with_profile = create(:user, _skip_creating_profile: false)
        user_with_profile.update!(username: "#{user_with_profile.username}_new")
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(user_with_profile.profile.id, "Profile")
      end
    end

    context "when non-displayed attributes change" do
      it "does not call SocialImageWorker.perform_async" do
        user.update!(twitter_username: "new_handle", last_comment_at: Time.current)
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end
  end

  describe "profile cache busting" do
    it "enqueues a profile identity cache bust when name changes" do
      sidekiq_assert_enqueued_with(job: Users::BustProfileIdentityCacheWorker, args: [user.id]) do
        user.update!(name: "New Name")
      end
    end

    it "enqueues a profile details cache bust when social handle changes" do
      sidekiq_assert_enqueued_with(job: Users::BustProfileDetailsCacheWorker, args: [user.id]) do
        user.update!(twitter_username: "new_twitter")
      end
    end

    it "does not enqueue identity cache bust for unrelated changes" do
      sidekiq_assert_no_enqueued_jobs(only: Users::BustProfileIdentityCacheWorker) do
        user.update!(last_comment_at: Time.current)
      end
    end

    it "busts the full profile cache and updates the user cache version when a base subscriber role is added",
       :aggregate_failures do
      original_updated_at = user.updated_at

      Timecop.travel(1.second.from_now) do
        sidekiq_assert_enqueued_with(job: Users::BustCacheWorker, args: [user.id]) do
          sidekiq_assert_enqueued_with(job: Users::RefreshCachedUserOnArticlesWorker, args: [user.id]) do
            user.add_role(:base_subscriber)
          end
        end
      end

      expect(user.reload.updated_at).to be > original_updated_at
    end

    it "enqueues a cached_user article refresh when base_subscriber is removed" do
      user.add_role(:base_subscriber)
      Users::RefreshCachedUserOnArticlesWorker.clear

      sidekiq_assert_enqueued_with(job: Users::RefreshCachedUserOnArticlesWorker, args: [user.id]) do
        user.remove_role(:base_subscriber)
      end
    end

    it "busts the full profile cache and updates the user cache version when a role is removed",
       :aggregate_failures do
      user.add_role(:trusted)
      user.reload
      original_updated_at = user.updated_at

      Timecop.travel(1.second.from_now) do
        sidekiq_assert_enqueued_with(job: Users::BustCacheWorker, args: [user.id]) do
          sidekiq_assert_no_enqueued_jobs(only: Users::RefreshCachedUserOnArticlesWorker) do
            user.remove_role(:trusted)
          end
        end
      end

      expect(user.reload.updated_at).to be > original_updated_at
    end

    it "does not bust the profile cache or touch the user when a role change rolls back",
       :aggregate_failures do
      original_updated_at = user.reload.updated_at

      Timecop.travel(1.second.from_now) do
        sidekiq_assert_no_enqueued_jobs(only: Users::BustCacheWorker) do
          sidekiq_assert_no_enqueued_jobs(only: Users::RefreshCachedUserOnArticlesWorker) do
            described_class.transaction(requires_new: true) do
              user.add_role(:base_subscriber)
              raise ActiveRecord::Rollback
            end
          end
        end
      end

      expect(user.reload.updated_at).to eq(original_updated_at)
    end
  end

  describe "profile spam checks" do
    it "enqueues a profile spam check when name contains trigger terms" do
      sidekiq_assert_enqueued_with(job: Users::HandleProfileSpamWorker, args: [user.id]) do
        user.update!(name: "Best Casino Deals")
      end
    end

    it "does not enqueue a profile spam check when name changes without trigger terms" do
      sidekiq_assert_no_enqueued_jobs(only: Users::HandleProfileSpamWorker) do
        user.update!(name: "Helpful Developer")
      end
    end
  end

  context "when indexing with Algolia", :algolia do
    it "indexes the user on create" do
      allow(AlgoliaSearch::SearchIndexWorker).to receive(:perform_async)
      create(:user)
      expect(AlgoliaSearch::SearchIndexWorker).to have_received(:perform_async).with("User", kind_of(Integer),
                                                                                     false).once
    end

    it "updates user index if user's name has changed" do
      allow(AlgoliaSearch::SearchIndexWorker).to receive(:perform_async)
      user.update(name: "New Name")
      expect(AlgoliaSearch::SearchIndexWorker).to have_received(:perform_async).with("User", user.id, false).once
    end

    describe "#bad_actor_or_empty_profile?" do
      it "returns false to a regular user" do
        user = build(:user, articles_count: 5, comments_count: 10, badge_achievements_count: 6)
        expect(user.bad_actor_or_empty_profile?).to be(false)
      end

      it "returns true if no content" do
        user = build(:user)
        expect(user.bad_actor_or_empty_profile?).to be(true)
      end

      it "returns true if the user has negative score" do
        user = build(:user, score: -500)
        expect(user.bad_actor_or_empty_profile?).to be(true)
      end

      it "returns true if the user has spam role" do
        user = build(:user)
        user.add_role(:spam)
        expect(user.bad_actor_or_empty_profile?).to be(true)
      end

      it "return true if user is suspended" do
        user = build(:user)
        user.add_role(:suspended)
        expect(user.bad_actor_or_empty_profile?).to be(true)
      end

      it "return true if user is banished" do
        user = build(:user)
        allow(user).to receive(:banished?).and_return(true)
        expect(user.bad_actor_or_empty_profile?).to be(true)
      end
    end
  end

  describe "type_of enum" do
    it "has the correct enum values" do
      expect(described_class.type_ofs).to eq({
                                               "member" => 0,
                                               "community_bot" => 1,
                                               "member_bot" => 2
                                             })
    end

    it "defaults to member" do
      new_user = described_class.new
      expect(new_user.type_of).to eq("member")
    end

    it "can be set to community_bot" do
      new_user = described_class.new(type_of: :community_bot)
      expect(new_user.type_of).to eq("community_bot")
    end

    it "can be set to member_bot" do
      new_user = described_class.new(type_of: :member_bot)
      expect(new_user.type_of).to eq("member_bot")
    end
  end

  describe "bot methods" do
    context "when user is a community bot" do
      let(:community_bot) { build_stubbed(:user, type_of: :community_bot) }

      it "returns true for community_bot?" do
        expect(community_bot.community_bot?).to be true
      end

      it "returns false for member_bot?" do
        expect(community_bot.member_bot?).to be false
      end

      it "returns true for bot?" do
        expect(community_bot.bot?).to be true
      end
    end

    context "when user is a member bot" do
      let(:member_bot) { build_stubbed(:user, type_of: :member_bot) }

      it "returns false for community_bot?" do
        expect(member_bot.community_bot?).to be false
      end

      it "returns true for member_bot?" do
        expect(member_bot.member_bot?).to be true
      end

      it "returns true for bot?" do
        expect(member_bot.bot?).to be true
      end
    end

    context "when user is a regular member" do
      let(:user) { build_stubbed(:user) }

      it "returns false for community_bot?" do
        expect(user.community_bot?).to be false
      end

      it "returns false for member_bot?" do
        expect(user.member_bot?).to be false
      end

      it "returns false for bot?" do
        expect(user.bot?).to be false
      end
    end
  end

  describe "#cancel_pending_email_change!" do
    it "clears the pending address and confirmation token without changing the current email" do
      user.update_columns(
        unconfirmed_email: "pending@example.com",
        confirmation_token: "pending-token",
        confirmation_sent_at: Time.current,
      )
      original_email = user.email

      expect(user.cancel_pending_email_change!).to eq("pending@example.com")

      user.reload
      expect(user.email).to eq(original_email)
      expect(user.unconfirmed_email).to be_nil
      expect(user.confirmation_token).to be_nil
      expect(user.confirmation_sent_at).to be_nil
      expect(user.confirmed_at).to be_present
    end

    it "returns nil when nothing is pending" do
      expect(user.cancel_pending_email_change!).to be_nil
      expect(user.reload.email).to be_present
    end
  end

  describe "#create_email_change_note" do
    it "creates a note when unconfirmed_email is set" do
      expect do
        user.update(email: "changed@example.com")
      end.to change(Note, :count).by(1)

      note = user.notes.last
      expect(note.reason).to eq("email_change_requested")
      expect(note.content).to include("changed@example.com")
      expect(note.author_id).to be_nil
    end

    it "does not create a note when unconfirmed_email is cleared" do
      user.update_columns(unconfirmed_email: "old@example.com")

      expect do
        user.update_columns(unconfirmed_email: nil)
      end.not_to change(Note, :count)
    end
  end

  describe "#create_password_change_note" do
    it "creates a note when password is changed" do
      expect do
        user.update(password: "newpassword123", password_confirmation: "newpassword123")
      end.to change(Note, :count).by(1)

      note = user.notes.last
      expect(note.reason).to eq("password_changed")
      expect(note.content).to eq("User changed their password")
      expect(note.author_id).to be_nil
    end
  end

  describe "community_bots_for_subforem scope" do
    let(:subforem) { create(:subforem) }
    let!(:community_bot) { create(:user, type_of: :community_bot, onboarding_subforem_id: subforem.id) }
    let!(:member_bot) { create(:user, type_of: :member_bot, onboarding_subforem_id: subforem.id) }
    let!(:regular_user) { create(:user, type_of: :member, onboarding_subforem_id: subforem.id) }
    let!(:other_subforem_bot) do
      create(:user, type_of: :community_bot, onboarding_subforem_id: create(:subforem, domain: "other.com").id)
    end

    it "returns only community bots for the specified subforem" do
      result = described_class.community_bots_for_subforem(subforem.id)
      expect(result).to include(community_bot)
      expect(result).not_to include(member_bot)
      expect(result).not_to include(regular_user)
      expect(result).not_to include(other_subforem_bot)
    end
  end

  describe "#unlimited_favorites?" do
    it "is true for an admin who curates" do
      expect(create(:user, :admin, :community_leader_level_1)).to be_unlimited_favorites
    end

    it "is true for a super admin who curates" do
      expect(create(:user, :super_admin, :community_leader_level_2)).to be_unlimited_favorites
    end

    it "is false for an admin who does not curate" do
      expect(create(:user, :admin)).not_to be_unlimited_favorites
    end

    it "is false for a curator who is not an admin" do
      expect(create(:user, :community_leader_level_1)).not_to be_unlimited_favorites
    end
  end

  describe "#favorite_base_allowance" do
    it "is 0 for a non-leader" do
      expect(create(:user).favorite_base_allowance).to eq(0)
    end

    it "is infinite for an admin curator" do
      expect(create(:user, :admin, :community_leader_level_1).favorite_base_allowance)
        .to eq(Float::INFINITY)
    end

    it "uses the level 1 setting for a level 1 leader" do
      allow(Settings::UserExperience).to receive(:community_leader_l1_favorite_allowance).and_return(5)
      expect(create(:user, :community_leader_level_1).favorite_base_allowance).to eq(5)
    end

    it "uses the level 2 setting for a level 2 leader" do
      allow(Settings::UserExperience).to receive(:community_leader_l2_favorite_allowance).and_return(10)
      expect(create(:user, :community_leader_level_2).favorite_base_allowance).to eq(10)
    end
  end

  describe "#favorite_allowance" do
    it "returns earned_favorites_count for a non-leader" do
      user.update!(earned_favorites_count: 3)
      expect(user.favorite_allowance).to eq(3)
    end

    it "is the base allowance for a fresh leader" do
      allow(Settings::UserExperience).to receive(:community_leader_l1_favorite_allowance).and_return(5)
      expect(create(:user, :community_leader_level_1).favorite_allowance).to eq(5)
    end

    it "decreases as the leader favorites within the refresh window" do
      allow(Settings::UserExperience).to receive_messages(
        community_leader_l1_favorite_allowance: 5, community_leader_favorite_refresh_hours: 24,
      )
      leader = create(:user, :community_leader_level_1)
      create(:article, user: other_user, favorited_by_user: leader, favorited_at: 1.hour.ago)

      expect(leader.favorite_allowance).to eq(4)
    end

    it "ignores favorites that have aged out of the refresh window" do
      allow(Settings::UserExperience).to receive_messages(
        community_leader_l1_favorite_allowance: 5, community_leader_favorite_refresh_hours: 24,
      )
      leader = create(:user, :community_leader_level_1)
      create(:article, user: other_user, favorited_by_user: leader, favorited_at: 2.days.ago)

      expect(leader.favorite_allowance).to eq(5)
    end

    it "is infinite for an admin curator, no matter what they have spent" do
      allow(Settings::UserExperience).to receive_messages(
        community_leader_l1_favorite_allowance: 1, community_leader_favorite_refresh_hours: 24,
      )
      admin_curator = create(:user, :admin, :community_leader_level_1)
      create(:article, user: other_user, favorited_by_user: admin_curator, favorited_at: 1.hour.ago)

      expect(admin_curator.favorite_allowance).to eq(Float::INFINITY)
    end
  end

  describe "#favorite_allowance_for_client" do
    it "returns the numeric allowance for a metered user" do
      user = create(:user, earned_favorites_count: 2)

      expect(user.favorite_allowance_for_client).to eq(2)
    end

    it "returns nil for an admin curator" do
      admin_curator = create(:user, :admin, :community_leader_level_1)

      expect(admin_curator.favorite_allowance_for_client).to be_nil
    end
  end

  describe "#confirmation_required?" do
    before { allow(ForemInstance).to receive(:smtp_enabled?).and_return(true) }

    it "sends no confirmation email to a user confirmed at creation (OAuth signup)" do
      user = build(:user, confirmed_at: nil)
      user.skip_confirmation!

      expect { user.save! }.not_to have_enqueued_mail(DeviseMailer, :confirmation_instructions)
    end

    it "sends a confirmation email to an unconfirmed signup" do
      expect { create(:user, confirmed_at: nil) }
        .to have_enqueued_mail(DeviseMailer, :confirmation_instructions)
    end

    it "short-circuits in memory for an already-confirmed user without checking ForemInstance.smtp_enabled?" do
      confirmed_user = build(:user, confirmed_at: Time.current)

      expect(confirmed_user.__send__(:confirmation_required?)).to be(false)
      expect(ForemInstance).not_to have_received(:smtp_enabled?)
    end
  end

  describe "#member_of_minimum_indexed_organization?" do
    let(:indexed_org) { create(:organization, baseline_score: 15) }
    let(:default_org) { create(:organization, baseline_score: 0) }

    it "returns true when the user is an active member of an organization with baseline_score > 0" do
      create(:organization_membership, user: user, organization: indexed_org, type_of_user: "member")
      expect(user.member_of_minimum_indexed_organization?).to be(true)
    end

    it "returns false when the user's membership in the organization is pending" do
      create(:organization_membership, user: user, organization: indexed_org, type_of_user: "pending")
      expect(user.member_of_minimum_indexed_organization?).to be(false)
    end

    it "returns false when the user belongs only to organizations with baseline_score 0" do
      create(:organization_membership, user: user, organization: default_org, type_of_user: "member")
      expect(user.member_of_minimum_indexed_organization?).to be(false)
    end
  end

  describe "database indexes" do
    it "has a partial index on unconfirmed_email for confirmation lookups" do
      index = described_class.connection.indexes(:users)
        .detect { |idx| idx.name == "index_users_on_unconfirmed_email" }

      expect(index).to have_attributes(columns: %w[unconfirmed_email], where: "(unconfirmed_email IS NOT NULL)")
    end
  end
end
