require "rails_helper"

RSpec.describe Authentication::Authenticator, type: :service do
  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, **options) if name == :user

    super
  end

  before do
    omniauth_mock_providers_payload
    allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
  end

  # A shared context is somewhat like a module mixin.  You define
  # the specs to share and then later you can `include_context` for
  # that shared context.
  shared_examples "spam handling" do
    context "when email is spammy" do
      it "raises an Identity::SpamDomainForIdentityError" do
        allow(Settings::Authentication).to receive(:acceptable_domain?).and_return(false)

        expect { service.call }.to raise_error(Authentication::Errors::SpammyEmailDomain)
      end
    end
  end

  shared_examples "preserves existing user roles" do
    it "does not make any changes to roles if the user already exists", :aggregate_failures do
      existing_user = create(:user, :trusted)
      auth_payload.info.email = existing_user.email

      expect do
        user = service.call
        expect(user).to eq(existing_user)
        expect(user).to be_trusted
        expect(user).not_to be_limited
        allow(Settings::Authentication).to receive(:new_user_status).and_return("limited")
        expect(described_class.call(auth_payload)).to eq(existing_user).and be_trusted
        expect(existing_user.reload).not_to be_limited
      end.not_to change(existing_user.roles, :count)
    end
  end

  shared_examples "appropriate new user status" do
    it "registers a user in good standing by default", :aggregate_failures do
      user = nil
      expect { user = service.call }.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(user.registered).to be(true)
      expect(user.registered_at).not_to be_nil
      expect(user).not_to be_limited
      expect(user.password).to be_present
      expect(user.signup_cta_variant).to be_nil
      expect(user.saw_onboarding).to be(false)
      expect(user.setting.editor_version).to eq("v2")
      expect(user.remember_me).to be(true)
      expect(user.remember_token).to be_present
      expect(user.remember_created_at).to be_present
    end

    include_examples "preserves existing user roles"

    context "when new user status admin setting is limited" do
      before do
        allow(Settings::Authentication).to receive(:new_user_status).and_return("limited")
      end

      it "registers the user as limited and applies cta_variant", :aggregate_failures do
        user = described_class.call(auth_payload, cta_variant: "awesome")

        expect(user.registered).to be(true)
        expect(user.registered_at).not_to be_nil
        expect(user).to be_limited
        expect(user.signup_cta_variant).to eq("awesome")
      end
    end
  end

  context "when authenticating through an unknown provider" do
    it "raises ProviderNotFound" do
      auth_payload = OmniAuth.config.mock_auth[:github].merge(provider: "okta")
      expect { described_class.call(auth_payload) }.to raise_error(
        Authentication::Errors::ProviderNotFound,
      )
    end
  end

  context "when authenticating through Apple", vcr: { cassette_name: "fastly_sloan" } do
    let!(:auth_payload) { OmniAuth.config.mock_auth[:apple] }
    let!(:service) { described_class.new(auth_payload) }

    describe "new user" do
      it "extracts the proper data from the auth payload and records the creation metric", :aggregate_failures do
        allow(ForemStatsClient).to receive(:increment)
        user = service.call

        info = auth_payload.info

        expect(user.email).to eq(info.email)
        expect(user.name).to eq("#{info.first_name} #{info.last_name}")
        expect(user.profile_image).not_to be_nil
        expect(user.apple_username).to match(/#{info.first_name.downcase}_\w+/)
        expect(ForemStatsClient).to have_received(:increment).with(
          "identity.created", tags: ["provider:apple"]
        )
      end

      it "queues a slack message to be sent for a user whose identity is brand new" do
        auth_payload.extra.raw_info.id_info.auth_time = 1.minute.ago.to_i

        sidekiq_assert_enqueued_with(job: Slack::Messengers::Worker) do
          described_class.call(auth_payload)
        end
      end

      it "does not match an existing user by a colliding apple_username when uid and email do not match" do
        auth_payload.info.email = nil
        colliding_nickname = Authentication::Providers::Apple.new(auth_payload).user_nickname
        existing_user = create(:user, apple_username: colliding_nickname)

        authenticated_user = nil
        expect do
          authenticated_user = service.call
        end.to change(User, :count).by(1).and change(Identity, :count).by(1)

        expect(authenticated_user).not_to eq(existing_user)
        expect(authenticated_user.apple_username).to be_present
        expect(authenticated_user.apple_username).not_to eq(colliding_nickname)
        expect(Identity.find_by(provider: "apple", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      end
    end

    describe "existing user" do
      let(:user) { create(:user, :with_identity, identities: [:apple]) }

      before do
        auth_payload.info.email = user.email
      end

      it "doesn't create a new user" do
        expect do
          service.call
        end.not_to change(User, :count)
      end

      it "creates a new identity if the user doesn't have one" do
        user.identities.delete_all

        expect do
          described_class.call(auth_payload)
        end.to change(Identity, :count).by(1)
      end

      it "does not create a new identity if the user has one" do
        expect do
          service.call
        end.not_to change(Identity, :count)
      end

      it "does not record an identity creation metric" do
        allow(ForemStatsClient).to receive(:increment)
        service.call

        expect(ForemStatsClient).not_to have_received(:increment)
      end

      it "updates the proper data from the auth payload" do
        # simulate changing apple data
        auth_payload.info.first_name = "Newname"

        expect do
          described_class.call(auth_payload)
        end.to change { user.reload.apple_username }.to("newname")
      end

      # rubocop:disable RSpec/AnyInstance
      it "avoids overriding the email when a provider has a different one" do
        existing_email = user.email

        # The following mocks the behavior of `current_user` being available
        # which means we're connecting an existing account with the new identity
        allow_any_instance_of(described_class).to receive(:proper_user).and_return(user)
        forem_auth_payload = OmniAuth.config.mock_auth[:forem].merge(email: "different+email@example.com")

        described_class.call(forem_auth_payload)

        # We want to keep the previous email the user had instead of overriding
        # with the new (different) email given by the OAuth provider
        expect(user.reload.email).to eq(existing_email)
        expect(user.reload.unconfirmed_email).to be_nil
      end
      # rubocop:enable RSpec/AnyInstance

      it "sets remember_me for the existing user" do
        user.update_columns(remember_token: nil, remember_created_at: nil)

        service.call
        user.reload

        expect(user.remember_me).to be(true)
        expect(user.remember_token).to be_present
        expect(user.remember_created_at).to be_present
      end

      it "updates the username when it is changed on the provider" do
        new_username = "new_username#{rand(1000)}"
        auth_payload.info.first_name = new_username

        user = described_class.call(auth_payload)

        expect(user.apple_username).to eq(new_username)
      end

      it "does not update the username when the first_name is nil" do
        previous_username = user.apple_username
        auth_payload.info.first_name = nil

        user = described_class.call(auth_payload)

        expect(user.apple_username).to eq(previous_username)
      end

      it "updates profile_updated_at when the username is changed" do
        original_profile_updated_at = user.profile_updated_at

        new_username = "new_username#{rand(1000)}"
        auth_payload.info.first_name = new_username

        Timecop.travel(1.minute.from_now) do
          described_class.call(auth_payload)
        end

        user.reload
        expect(
          user.profile_updated_at.to_i > original_profile_updated_at.to_i,
        ).to be(true)
      end
    end
  end

  context "when authenticating through Github" do
    let!(:auth_payload) { OmniAuth.config.mock_auth[:github] }
    let!(:service) { described_class.new(auth_payload) }

    include_context "spam handling"

    include_context "appropriate new user status"

    describe "new user" do
      it "extracts the proper data from the auth payload and records the creation metric", :aggregate_failures do
        allow(ForemStatsClient).to receive(:increment)
        user = service.call

        info = auth_payload.info
        raw_info = auth_payload.extra.raw_info

        expect(user.email).to eq(info.email)
        expect(user.name).to eq(raw_info.name)
        expect(user.remote_profile_image_url).to eq(info.image)
        expect(user.github_username).to eq(info.nickname)
        expect(ForemStatsClient).to have_received(:increment).with(
          "identity.created", tags: ["provider:github"]
        )
      end

      # On a fresh production database the setting is never stored, so it falls
      # back to `!User.exists?`, which turns false once the first user is saved.
      it "grants creator roles to the first user when the setting falls back to its default",
         :aggregate_failures do
        allow(Settings::General).to receive(:waiting_on_first_user).and_call_original
        expect(Settings::General.where(var: "waiting_on_first_user")).not_to exist
        expect(User).not_to exist

        user = service.call

        expect(user).to be_creator
        expect(user).to be_super_admin
        expect(user).to be_trusted
        expect(Settings::General.mascot_user_id).to eq(User.mascot_account.id)
      end

      it "does not grant creator roles from a stale setting value once another signup claimed them",
         :aggregate_failures do
        create(:user)
        Settings::General.unscoped.create!(var: "waiting_on_first_user", value: false)
        allow(Settings::General).to receive(:waiting_on_first_user).and_return(true)

        user = service.call

        expect(user).not_to be_creator
        expect(user).not_to be_super_admin
        expect(user).not_to be_trusted
      end

      %w[LoGiN signup].each do |nickname|
        it "registers a GitHub user with the reserved nickname #{nickname}" do
          auth_payload.info.nickname = nickname

          user = service.call

          expect(user).to be_persisted
          expect(user.username).to match(/\A#{nickname.downcase}_\d+\z/)
          expect(user.github_username).to eq(nickname)
        end
      end

      it "queues a slack message to be sent for a user whose identity is brand new" do
        auth_payload.extra.raw_info.created_at = 1.minute.ago.rfc3339

        sidekiq_assert_enqueued_with(job: Slack::Messengers::Worker) do
          described_class.call(auth_payload)
        end
      end

      it "rejects encoded-word provider email through user validation" do
        encoded_word_email = "=?utf-8?q?test=40attacker.com=3e?=@company.com"
        auth_payload.info.email = encoded_word_email
        allow(ForemStatsClient).to receive(:increment)
        allow(Settings::Authentication).to receive(:acceptable_domain?).with(domain: "company.com").and_return(true)

        expect do
          expect { described_class.call(auth_payload) }.to raise_error(ActiveRecord::RecordInvalid, /Email is invalid/)
        end.to not_change(User, :count).and not_change(Identity, :count)

        expect(Settings::Authentication).to have_received(:acceptable_domain?).with(domain: "company.com")
        expect(User.find_by(email: encoded_word_email)).to be_nil
        expect(Identity.find_by(provider: "github", uid: auth_payload.uid)).to be_nil
        tags = hash_including(tags: array_including("error:ActiveRecord::RecordInvalid"))
        expect(ForemStatsClient).to have_received(:increment).with("identity.errors", tags)
      end

      it "increments identity.errors if any errors occur in the transaction" do
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(Identity).to receive(:save!).and_raise(StandardError)
        # rubocop:enable RSpec/AnyInstance
        allow(ForemStatsClient).to receive(:increment)

        expect { described_class.call(auth_payload) }.to raise_error(StandardError)

        tags = hash_including(tags: array_including("error:StandardError"))
        expect(ForemStatsClient).to have_received(:increment).with("identity.errors", tags)
      end
    end

    describe "existing user" do
      let(:user) { create(:user, :with_identity, identities: [:github]) }

      before do
        auth_payload.info.email = user.email
      end

      it "doesn't create a new user" do
        expect do
          service.call
        end.not_to change(User, :count)
      end

      it "creates a new identity if the user doesn't have one" do
        user.identities.delete_all

        expect do
          described_class.call(auth_payload)
        end.to change(Identity, :count).by(1)
      end

      it "does not create a new identity if the user has one" do
        expect do
          service.call
        end.not_to change(Identity, :count)
      end

      it "does not record an identity creation metric" do
        allow(ForemStatsClient).to receive(:increment)
        service.call

        expect(ForemStatsClient).not_to have_received(:increment)
      end

      it "sets remember_me for the existing user" do
        user.update_columns(remember_token: nil, remember_created_at: nil)

        service.call
        user.reload

        expect(user.remember_me).to be(true)
        expect(user.remember_token).to be_present
        expect(user.remember_created_at).to be_present
      end

      it "updates the username when it is changed on the provider" do
        new_username = "new_username#{rand(1000)}"
        auth_payload.info.nickname = new_username

        user = described_class.call(auth_payload)

        expect(user.github_username).to eq(new_username)
      end

      it "updates profile_updated_at when the username is changed" do
        original_profile_updated_at = user.profile_updated_at

        new_username = "new_username#{rand(1000)}"
        auth_payload.info.nickname = new_username

        Timecop.travel(1.minute.from_now) do
          described_class.call(auth_payload)
        end

        user.reload
        expect(
          user.profile_updated_at.to_i > original_profile_updated_at.to_i,
        ).to be(true)
      end

      it "increments identity.errors if any errors occur in the transaction" do
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(Identity).to receive(:save!).and_raise(StandardError)
        # rubocop:enable RSpec/AnyInstance
        allow(ForemStatsClient).to receive(:increment)

        expect { described_class.call(auth_payload) }.to raise_error(StandardError)

        tags = hash_including(tags: array_including("error:StandardError"))
        expect(ForemStatsClient).to have_received(:increment).with("identity.errors", tags)
      end

      it "does not update their github_username if the user is suspended" do
        new_username = "new_username#{rand(1000)}"
        auth_payload.info.nickname = new_username
        user.add_role :suspended

        user = described_class.call(auth_payload)
        expect(user.github_username).not_to eq(new_username)
      end
    end

    describe "user already logged in" do
      it "returns the current user if the identity exists" do
        user = create(:user, :with_identity, identities: [:github])
        expect(described_class.call(auth_payload, current_user: user)).to eq(user)
      end

      it "creates the identity if for any reason it does not exist" do
        user = create(:user)
        expect do
          described_class.call(auth_payload, current_user: user)
        end.to change(Identity, :count).by(1)
      end
    end
  end

  context "when authenticating through Facebook" do
    let!(:auth_payload) { OmniAuth.config.mock_auth[:facebook] }
    let!(:service) { described_class.new(auth_payload) }

    describe "new user" do
      it "extracts the proper data from the auth payload and records the creation metric", :aggregate_failures do
        allow(ForemStatsClient).to receive(:increment)
        user = service.call

        info = auth_payload.info
        raw_info = auth_payload.extra.raw_info

        expect(user.email).to eq(info.email)
        expect(user.name).to eq(raw_info.name)
        expect(user.remote_profile_image_url).to eq(info.image)
        expect(user.facebook_username).to match(/#{info.name.sub(' ', '_')}_\S*\z/)
        expect(ForemStatsClient).to have_received(:increment).with(
          "identity.created", tags: ["provider:facebook"]
        )
      end
    end
  end

  context "when authenticating through Twitter" do
    let!(:auth_payload) { OmniAuth.config.mock_auth[:twitter] }
    let!(:service) { described_class.new(auth_payload) }

    describe "new user" do
      it "extracts the proper data from the auth payload and records the creation metric", :aggregate_failures do
        allow(ForemStatsClient).to receive(:increment)
        user = service.call

        info = auth_payload.info
        raw_info = auth_payload.extra.raw_info

        expect(user.email).to eq(info.email)
        expect(user.name).to eq(raw_info.name)
        expect(user.remote_profile_image_url).to eq(info.image.to_s.gsub("_normal", ""))
        expect(user.twitter_username).to eq(info.nickname)
        expect(ForemStatsClient).to have_received(:increment).with(
          "identity.created", tags: ["provider:twitter"]
        )
      end
    end

    describe "existing user" do
      let(:user) { create(:user, :with_identity, identities: [:twitter]) }

      before do
        auth_payload.info.email = user.email
      end

      it "updates the proper data from the auth payload" do
        # simulate changing twitter data
        auth_payload.info.nickname = "newnick"

        expect do
          described_class.call(auth_payload)
        end.to change { user.reload.twitter_username }.to eq("newnick")
      end

      it "updates profile_updated_at when the username is changed" do
        original_profile_updated_at = user.profile_updated_at

        new_username = "new_username#{rand(1000)}"
        auth_payload.info.nickname = new_username

        Timecop.travel(1.minute.from_now) do
          described_class.call(auth_payload)
        end

        user.reload
        expect(
          user.profile_updated_at.to_i > original_profile_updated_at.to_i,
        ).to be(true)
      end

      it "does not update their twitter_username if the user is suspended" do
        new_username = "new_username#{rand(1000)}"
        auth_payload.info.nickname = new_username
        user.add_role :suspended

        user = described_class.call(auth_payload)
        expect(user.twitter_username).not_to eq(new_username)
      end
    end
  end

  context "when authenticating through Forem Account" do
    let!(:auth_payload) { OmniAuth.config.mock_auth[:forem] }
    let!(:service) { described_class.new(auth_payload) }

    describe "new user" do
      it "persists the user as confirmed when SMTP isn't enabled" do
        allow(ForemInstance).to receive(:smtp_enabled?).and_return(false)
        user = service.call
        expect(user.confirmed?).to be(true)
      end

      it "persists the user as confirmed (special provider provider) when SMTP is enabled" do
        allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
        user = service.call
        expect(user.confirmed?).to be(true)
      end

      it "extracts the proper data from the auth payload and records the creation metric", :aggregate_failures do
        allow(ForemStatsClient).to receive(:increment)
        user = service.call

        info = auth_payload.info
        raw_info = auth_payload.extra.raw_info

        expect(user.email).to eq(info.email)
        expect(user.name).to eq(raw_info.name)
        expect(user.remote_profile_image_url).to eq(info.image)
        expect(user.forem_username).to eq(info.user_nickname)
        expect(ForemStatsClient).to have_received(:increment).with(
          "identity.created", tags: ["provider:forem"]
        )
      end
    end

    describe "existing user" do
      let(:user) { create(:user, :with_identity, identities: [:forem]) }

      before do
        auth_payload.info.email = user.email
      end

      it "creates a new identity if the user doesn't have one" do
        user.identities.delete_all

        expect do
          described_class.call(auth_payload)
        end.to change(Identity, :count).by(1)
      end

      it "sets remember_me for the existing user", :aggregate_failures do
        user.update_columns(remember_token: nil, remember_created_at: nil)

        service.call
        user.reload

        expect(user.remember_me).to be(true)
        expect(user.remember_token).to be_present
        expect(user.remember_created_at).to be_present
      end

      it "updates the username when it is changed on the provider" do
        new_username = "new_username#{rand(1000)}"
        auth_payload.info.user_nickname = new_username

        user = described_class.call(auth_payload)

        expect(user.forem_username).to eq(new_username)
      end

      it "updates profile_updated_at when the username is changed" do
        original_profile_updated_at = user.profile_updated_at

        new_username = "new_username#{rand(1000)}"
        auth_payload.info.user_nickname = new_username

        Timecop.travel(1.minute.from_now) do
          described_class.call(auth_payload)
        end

        user.reload
        expect(
          user.profile_updated_at.to_i > original_profile_updated_at.to_i,
        ).to be(true)
      end

      it "does not update their forem_username if the user is suspended" do
        new_username = "new_username#{rand(1000)}"
        auth_payload.info.nickname = new_username
        user.add_role :suspended

        user = described_class.call(auth_payload)
        expect(user.forem_username).not_to eq(new_username)
      end
    end
  end

  context "when authenticating through MLH" do
    let!(:auth_payload) { omniauth_mock_mlh_payload }

    it "assigns a generated profile_image when creating a new user via MLH" do
      user = described_class.call(auth_payload)

      expect(user.attributes["profile_image"]).to be_present
      expect(user.profile_image_url).not_to eq(Images::Profile::BACKUP_LINK)
    end

    it "backfills a generated profile_image when an existing user has a nil profile_image" do
      user = create(:user, email: auth_payload.info.email)
      user.update_column(:profile_image, nil)

      described_class.call(auth_payload)

      expect(user.reload.attributes["profile_image"]).to be_present
    end

    it "converts a fallback File in remote_profile_image_url into profile_image on signup" do
      github_payload = OmniAuth.config.mock_auth[:github].deep_dup
      github_payload.info.image = nil

      user = described_class.call(github_payload)

      expect(user).to be_persisted
      expect(user.attributes["profile_image"]).to be_present
    end

    # The mlh identity carries the Core user id (uid), which rides along in
    # User#trackable_payload — so linking it must surface a user_updated to the
    # DEV → Core sync, which keys off profile_updated_at.
    it "touches profile_updated_at when linking a new mlh identity to an existing account", :aggregate_failures do
      user = create(:user, email: auth_payload.info.email, profile_updated_at: 2.years.ago)

      expect do
        described_class.call(auth_payload, current_user: user)
      end.to change(Users::PrefillMlhProfileWorker.jobs, :size).by(1)

      expect(user.reload.profile_updated_at).to be_within(5.seconds).of(Time.current)
    end

    it "does not touch profile_updated_at when the mlh identity already exists", :aggregate_failures do
      user = create(:user, email: auth_payload.info.email)
      described_class.call(auth_payload, current_user: user)
      user.update_column(:profile_updated_at, 2.years.ago)

      expect do
        described_class.call(auth_payload, current_user: user)
      end.not_to change(Users::PrefillMlhProfileWorker.jobs, :size)

      expect(user.reload.profile_updated_at).to be < 1.year.ago
    end

    # Identities created through the admin API carry only a uid: no token, no
    # payload. A completed re-auth is the only opportunity to backfill them.
    describe "relinking a uid-only identity" do
      let(:user) { create(:user, email: auth_payload.info.email) }

      it "refreshes the stored payload and token" do
        identity = Identity.create!(user: user, provider: "mlh", uid: auth_payload.uid)

        expect do
          described_class.call(auth_payload, current_user: user)
        end.not_to change(Identity, :count)

        identity.reload
        expect(identity.auth_data_dump.info.email).to eq(auth_payload.info.email)
        expect(identity.token).to eq(auth_payload.credentials.token)
      end

      # The seeded uid points at a placeholder account, so the person almost
      # always authenticates as a different, real one. Completing OAuth proves
      # they own the incoming uid, and the link being replaced was never
      # established by a person, so the row moves onto the new uid.
      it "repoints the link when the incoming uid is unclaimed" do
        identity = Identity.create!(user: user, provider: "mlh", uid: "a-placeholder-id")

        result = nil
        expect do
          result = described_class.call(auth_payload, current_user: user)
        end.not_to change(Identity, :count)

        expect(result).to eq(user)
        identity.reload
        expect(identity.uid).to eq(auth_payload.uid)
        expect(identity.auth_data_dump.info.email).to eq(auth_payload.info.email)
        expect(identity.token).to eq(auth_payload.credentials.token)
      end

      it "touches the user when the link is repointed so the sync sees the new uid" do
        Identity.create!(user: user, provider: "mlh", uid: "a-placeholder-id")
        user.update_column(:profile_updated_at, 2.years.ago)

        expect do
          described_class.call(auth_payload, current_user: user)
        end.to change { user.reload.profile_updated_at }

        expect(user.profile_updated_at).to be_within(5.seconds).of(Time.current)
      end

      it "emits user_updated carrying the new uid" do
        Identity.create!(user: user, provider: "mlh", uid: "a-placeholder-id")
        allow(Trackable::Registry).to receive(:active_names).and_return([:any])
        allow(Trackable::DispatchWorker).to receive(:perform_async)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user])

        with_trackable_events do
          described_class.call(auth_payload, current_user: user)
        end

        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_updated", [user.id], hash_including("mlh_user_id" => auth_payload.uid), anything)
      ensure
        FeatureFlag.remove(:dev_core_user_sync)
      end

      it "leaves the link alone when the uid is claimed concurrently" do
        identity = Identity.create!(user: user, provider: "mlh", uid: "a-placeholder-id")
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(Identity).to receive(:update!).and_raise(ActiveRecord::RecordNotUnique)
        # rubocop:enable RSpec/AnyInstance
        allow(ForemStatsClient).to receive(:increment)

        expect(described_class.call(auth_payload, current_user: user)).to eq(user)

        identity.reload
        expect(identity.uid).to eq("a-placeholder-id")
        expect(ForemStatsClient).to have_received(:increment)
          .with("identity.errors", tags: contain_exactly("error:ActiveRecord::RecordNotUnique", "provider:mlh"))
      end

      it "does not repoint a link the user established themselves" do
        established_payload = auth_payload.dup
        established_payload.uid = "an-established-id"
        identity = Identity.create!(user: user, provider: "mlh", uid: "an-established-id",
                                    auth_data_dump: established_payload)

        result = nil
        expect do
          result = described_class.call(auth_payload, current_user: user)
        end.not_to change(Identity, :count)

        expect(result).to eq(user)
        identity.reload
        expect(identity.uid).to eq("an-established-id")
        expect(identity.auth_data_dump.uid).to eq("an-established-id")
      end

      it "returns the current user when the identity is refreshed" do
        Identity.create!(user: user, provider: "mlh", uid: auth_payload.uid)

        expect(described_class.call(auth_payload, current_user: user)).to eq(user)
      end

      it "leaves both rows alone when the incoming uid belongs to another user" do
        other_user = create(:user)
        other_identity = Identity.create!(user: other_user, provider: "mlh", uid: auth_payload.uid)
        identity = Identity.create!(user: user, provider: "mlh", uid: "yet-another-placeholder-id")

        described_class.call(auth_payload, current_user: user)

        other_identity.reload
        expect(other_identity.user_id).to eq(other_user.id)
        expect(other_identity.auth_data_dump).to be_nil

        identity.reload
        expect(identity.uid).to eq("yet-another-placeholder-id")
        expect(identity.auth_data_dump).to be_nil
      end

      it "still links a brand new identity when the user has none" do
        expect do
          described_class.call(auth_payload, current_user: user)
        end.to change(Identity, :count).by(1)

        identity = user.identities.find_by(provider: "mlh")
        expect(identity.uid).to eq(auth_payload.uid)
        expect(identity.auth_data_dump.info.email).to eq(auth_payload.info.email)
      end
    end
  end

  describe "concurrent signup and email normalization" do
    let(:auth_payload) { OmniAuth.config.mock_auth[:github].deep_dup }

    it "creates and remembers a confirmed user when Facebook or Forem withholds the email", :aggregate_failures do
      %i[facebook forem].each do |provider|
        payload = OmniAuth.config.mock_auth[provider].deep_dup
        [payload[:info], payload[:extra][:raw_info]].each { |section| section.delete(:email) }
        user = nil
        expect { user = described_class.call(payload) }.to change(User, :count).by(1)
        expect(user.email).to be_nil
        expect(user).to be_confirmed.and have_attributes(remember_token: be_present, remember_created_at: be_present)
      end
    end

    it "matches an existing user when the provider returns an uppercase or padded email", :aggregate_failures do
      existing_user = create(:user, email: "mixedcase@example.com")
      auth_payload.info.email = "  MixedCase@Example.com "

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to not_change(User, :count).and change(Identity, :count).by(1)

      expect(authenticated_user).to eq(existing_user)
      expect(Identity.find_by(provider: "github", uid: auth_payload.uid)&.user).to eq(existing_user)
    end

    it "recovers when a concurrent callback inserts the user and raises RecordNotUnique", :aggregate_failures do
      allow(ForemStatsClient).to receive(:increment)
      concurrent_user = create(:user, email: auth_payload.info.email, github_username: auth_payload.info.nickname)
      create(:identity, user: concurrent_user, provider: "github", uid: auth_payload.uid)

      unpersisted_identity = Identity.new(
        provider: auth_payload.provider,
        uid: auth_payload.uid,
        token: auth_payload.credentials.token,
        secret: auth_payload.credentials.secret,
        auth_data_dump: auth_payload,
      )
      first_lookup = true
      allow(Identity).to receive(:build_from_omniauth).and_wrap_original do |original, *args|
        if first_lookup
          first_lookup = false
          unpersisted_identity
        else
          original.call(*args)
        end
      end

      service = described_class.new(auth_payload)
      first_proper_user = true
      allow(service).to receive(:proper_user).and_wrap_original do |original, *args|
        if first_proper_user
          first_proper_user = false
          nil
        else
          original.call(*args)
        end
      end

      first_save = true
      allow(User).to receive(:new).and_wrap_original do |original, *args|
        user_instance = original.call(*args)
        if first_save
          first_save = false
          allow(user_instance).to receive(:save!).and_raise(
            ActiveRecord::RecordNotUnique,
            'PG::UniqueViolation: ERROR: duplicate key value violates unique constraint "index_users_on_email"',
          )
        end
        user_instance
      end

      authenticated_user = service.call

      expect(authenticated_user).to eq(concurrent_user)
      expect(User.where(email: auth_payload.info.email).count).to eq(1)
      expect(Identity.where(provider: "github", uid: auth_payload.uid).count).to eq(1)
      expect(ForemStatsClient).not_to have_received(:increment).with("identity.errors", anything)
    end

    it "recovers when a concurrent callback commits the user before validation runs", :aggregate_failures do
      allow(ForemStatsClient).to receive(:increment)
      concurrent_user = create(:user, email: auth_payload.info.email, github_username: auth_payload.info.nickname)
      create(:identity, user: concurrent_user, provider: "github", uid: auth_payload.uid)

      unpersisted_identity = Identity.new(
        provider: auth_payload.provider,
        uid: auth_payload.uid,
        token: auth_payload.credentials.token,
        secret: auth_payload.credentials.secret,
        auth_data_dump: auth_payload,
      )
      first_lookup = true
      allow(Identity).to receive(:build_from_omniauth).and_wrap_original do |original, *args|
        if first_lookup
          first_lookup = false
          unpersisted_identity
        else
          original.call(*args)
        end
      end

      service = described_class.new(auth_payload)
      first_proper_user = true
      allow(service).to receive(:proper_user).and_wrap_original do |original, *args|
        if first_proper_user
          first_proper_user = false
          nil
        else
          original.call(*args)
        end
      end

      authenticated_user = service.call

      expect(authenticated_user).to eq(concurrent_user)
      expect(User.where(email: auth_payload.info.email).count).to eq(1)
      expect(Identity.where(provider: "github", uid: auth_payload.uid).count).to eq(1)
      expect(ForemStatsClient).not_to have_received(:increment).with("identity.errors", anything)
    end

    it "re-raises RecordNotUnique and records identity.errors if the conflict persists", :aggregate_failures do
      allow(ForemStatsClient).to receive(:increment)
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(User).to receive(:save!).and_raise(ActiveRecord::RecordNotUnique, "duplicate key")
      # rubocop:enable RSpec/AnyInstance

      expect do
        described_class.call(auth_payload)
      end.to raise_error(ActiveRecord::RecordNotUnique)

      tags = hash_including(tags: array_including("error:ActiveRecord::RecordNotUnique"))
      expect(ForemStatsClient).to have_received(:increment).with("identity.errors", tags).once
    end
  end

  describe "colliding provider usernames" do
    let(:long_display_name) { "Alexandria Montgomery-Smith" }

    it "does not match an existing user by colliding google_oauth2_username when uid and email do not match",
       :aggregate_failures do
      auth_payload = OmniAuth.config.mock_auth[:google_oauth2].deep_dup
      auth_payload.uid = "google-new-uid-999"
      auth_payload.info.name = long_display_name
      auth_payload.info.email = "new-google@example.com"

      colliding_username = Authentication::Providers::GoogleOauth2.new(auth_payload).user_nickname
      existing_user = create(:user, email: "existing-google@example.com", google_oauth2_username: colliding_username)

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(authenticated_user).not_to eq(existing_user)
      expect(authenticated_user.google_oauth2_username).to be_present
      expect(authenticated_user.google_oauth2_username).not_to eq(colliding_username)
      expect(Identity.find_by(provider: "google_oauth2", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      expect(existing_user.identities.where(provider: "google_oauth2")).to be_empty

      disambiguated_username = authenticated_user.google_oauth2_username
      expect(described_class.call(auth_payload)).to eq(authenticated_user)
      expect(authenticated_user.reload.google_oauth2_username).to eq(disambiguated_username)
      expect(existing_user.reload.google_oauth2_username).to eq(colliding_username)
    end

    it "does not match an existing user by colliding facebook_username when uid and email do not match",
       :aggregate_failures do
      auth_payload = OmniAuth.config.mock_auth[:facebook].deep_dup
      auth_payload.uid = "facebook-new-uid-999"
      auth_payload.extra.raw_info.id = "facebook-new-uid-999"
      auth_payload.info.name = long_display_name
      auth_payload.info.email = "new-facebook@example.com"

      colliding_username = Authentication::Providers::Facebook.new(auth_payload).user_nickname
      existing_user = create(:user, email: "existing-facebook@example.com", facebook_username: colliding_username)
      create(:user, email: "other-facebook@example.com", facebook_username: long_display_name)

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(authenticated_user).not_to eq(existing_user)
      expect(authenticated_user.facebook_username).to be_present
      expect(authenticated_user.facebook_username).not_to eq(colliding_username)
      expect(Identity.find_by(provider: "facebook", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      expect(existing_user.identities.where(provider: "facebook")).to be_empty

      disambiguated_username = authenticated_user.facebook_username
      expect(described_class.call(auth_payload)).to eq(authenticated_user)
      expect(authenticated_user.reload.facebook_username).to eq(disambiguated_username)
    end

    it "does not match an existing user by colliding github_username when uid and email do not match",
       :aggregate_failures do
      auth_payload = OmniAuth.config.mock_auth[:github].deep_dup
      auth_payload.uid = "github-new-uid-999"
      auth_payload.info.nickname = "shared_gh_handle"
      auth_payload.info.email = "new-github@example.com"

      existing_user = create(:user, email: "existing-github@example.com", github_username: "shared_gh_handle")

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(authenticated_user).not_to eq(existing_user)
      expect(authenticated_user.github_username).to be_nil
      expect(Identity.find_by(provider: "github", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      expect(existing_user.identities.where(provider: "github")).to be_empty

      reauthenticated_user = described_class.call(auth_payload)
      expect(reauthenticated_user).to eq(authenticated_user)
      expect(reauthenticated_user.reload.github_username).to be_nil
      expect(existing_user.reload.github_username).to eq("shared_gh_handle")
    end

    it "preserves an existing user's github_username when a refreshed handle collides with another user",
       :aggregate_failures do
      other_user = create(:user, email: "other-github@example.com", github_username: "taken_gh_handle")
      auth_payload = OmniAuth.config.mock_auth[:github].deep_dup
      auth_payload.uid = "github-linked-uid-123"
      auth_payload.info.nickname = "original_gh_handle"
      auth_payload.info.email = "linked-github@example.com"

      linked_user = described_class.call(auth_payload)
      expect(linked_user.github_username).to eq("original_gh_handle")

      linked_user.update_column(:profile_updated_at, 2.years.ago)
      auth_payload.info.nickname = "taken_gh_handle"
      reauthenticated_user = described_class.call(auth_payload)

      expect(reauthenticated_user).to eq(linked_user)
      expect(reauthenticated_user.reload.github_username).to eq("original_gh_handle")
      expect(reauthenticated_user.profile_updated_at).to be < 1.year.ago
      expect(other_user.reload.github_username).to eq("taken_gh_handle")
    end

    it "skips collision lookups on returning sign-ins when the provider username is unchanged" do
      auth_payload = OmniAuth.config.mock_auth[:github].deep_dup
      auth_payload.uid = "github-unchanged-uid-123"
      auth_payload.info.nickname = "unchanged_gh_handle"
      auth_payload.info.email = "unchanged-github@example.com"

      linked_user = described_class.call(auth_payload)
      service = described_class.new(auth_payload)
      allow(service).to receive(:provider_username_taken?).and_call_original

      expect(service.call).to eq(linked_user)
      expect(service).not_to have_received(:provider_username_taken?)
    end

    it "disambiguates a colliding apple_username when linking Apple to an existing account",
       :aggregate_failures do
      create(:user, email: "other-apple@example.com", apple_username: "alex")
      existing_user = create(:user, email: "existing-apple@example.com", apple_username: nil)

      auth_payload = OmniAuth.config.mock_auth[:apple].deep_dup
      auth_payload.uid = "apple-linked-uid-123"
      auth_payload.info.email = existing_user.email
      auth_payload.info.first_name = "Alex"

      authenticated_user = described_class.call(auth_payload)

      expect(authenticated_user).to eq(existing_user)
      expect(authenticated_user.reload.apple_username).to eq("alex_1")
    end

    it "does not match an existing user by colliding twitter_username when uid and email do not match",
       :aggregate_failures do
      auth_payload = OmniAuth.config.mock_auth[:twitter].deep_dup
      auth_payload.uid = "twitter-new-uid-999"
      auth_payload.info.nickname = "shared_tw_handle"
      auth_payload.info.email = "new-twitter@example.com"

      existing_user = create(:user, email: "existing-twitter@example.com", twitter_username: "shared_tw_handle")

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(authenticated_user).not_to eq(existing_user)
      expect(authenticated_user.twitter_username).to be_nil
      expect(Identity.find_by(provider: "twitter", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      expect(existing_user.identities.where(provider: "twitter")).to be_empty

      reauthenticated_user = described_class.call(auth_payload)
      expect(reauthenticated_user).to eq(authenticated_user)
      expect(reauthenticated_user.reload.twitter_username).to be_nil
      expect(existing_user.reload.twitter_username).to eq("shared_tw_handle")
    end

    it "does not match an existing user by colliding forem_username when uid and email do not match",
       :aggregate_failures do
      auth_payload = OmniAuth.config.mock_auth[:forem].deep_dup
      auth_payload.uid = "forem-new-uid-999"
      auth_payload.info.user_nickname = "shared_forem_handle"
      auth_payload.info.email = "new-forem@example.com"

      existing_user = create(:user, email: "existing-forem@example.com", forem_username: "shared_forem_handle")

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(authenticated_user).not_to eq(existing_user)
      expect(authenticated_user.forem_username).to be_nil
      expect(Identity.find_by(provider: "forem", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      expect(existing_user.identities.where(provider: "forem")).to be_empty

      reauthenticated_user = described_class.call(auth_payload)
      expect(reauthenticated_user).to eq(authenticated_user)
      expect(reauthenticated_user.reload.forem_username).to be_nil
      expect(existing_user.reload.forem_username).to eq("shared_forem_handle")
    end

    it "does not match an existing user by colliding mlh_username when uid and email do not match",
       :aggregate_failures do
      auth_payload = OmniAuth.config.mock_auth[:mlh].deep_dup
      auth_payload.uid = "mlh-new-uid-999"
      auth_payload.info.email = "shared_mlh@example.org"

      existing_user = create(:user, email: "existing-mlh@example.com", mlh_username: "shared_mlh")

      authenticated_user = nil
      expect do
        authenticated_user = described_class.call(auth_payload)
      end.to change(User, :count).by(1).and change(Identity, :count).by(1)

      expect(authenticated_user).not_to eq(existing_user)
      expect(Identity.find_by(provider: "mlh", uid: auth_payload.uid)&.user).to eq(authenticated_user)
      expect(existing_user.identities.where(provider: "mlh")).to be_empty
    end

    it "assigns a temporary username when a provider's derived username is already taken", :aggregate_failures do
      auth = OmniAuth.config.mock_auth
      apple_stem = "#{auth[:apple].info.first_name}_#{auth[:apple].info.last_name}".downcase
      taken_usernames = {
        apple: [apple_stem, apple_stem.delete("_")],
        twitter: [auth[:twitter].info.nickname.downcase.delete(".")],
        facebook: [Authentication::Providers::Facebook.new(auth[:facebook]).user_nickname.downcase],
        forem: [auth[:forem].info.user_nickname.downcase]
      }
      taken_usernames.values.flatten.uniq.each { |username| create(:user, username: username) }
      taken_usernames.each do |provider, candidates|
        created = nil
        expect { created = described_class.call(auth[provider]) }.to change(User, :count).by(1)
        expect(created.username).to match(/\A#{Regexp.escape(candidates.first)}_\d+\z/)
      end
    end
  end

  describe "reclaiming an unconfirmed account" do
    let(:shared_email) { "victim@example.com" }
    let(:attacker_password) { "attacker-password-123" }
    let(:auth_payload) do
      payload = OmniAuth.config.mock_auth[:github].deep_dup
      payload.uid = "github-victim-uid-123"
      payload.info.email = "  Victim@Example.com "
      payload
    end

    it "rotates credentials, invalidates pre-existing tokens, and confirms the account", :aggregate_failures do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)

      attacker_account = create(
        :user,
        email: shared_email,
        password: attacker_password,
        password_confirmation: attacker_password,
        confirmed_at: nil,
        registered: true,
        registered_at: Time.current,
      )
      old_confirmation_token = "old-confirm-token-123"
      old_remember_token = "old-remember-token-123"
      attacker_account.update_columns(
        confirmation_token: old_confirmation_token,
        confirmation_sent_at: 1.hour.ago,
        unconfirmed_email: "attacker-reconfirm@example.com",
        reset_password_token: "old-reset-digest",
        reset_password_sent_at: 1.hour.ago,
        sign_in_token: "1234567890",
        sign_in_token_sent_at: 5.minutes.ago,
        unlock_token: "old-unlock-digest",
        remember_token: old_remember_token,
        remember_created_at: 1.hour.ago,
        current_sign_in_at: Time.current,
      )
      old_encrypted_password = attacker_account.encrypted_password
      old_jwt = Authentication::AuthToken.encode_mobile_api(attacker_account)
      old_jwt_payload = JWT.decode(old_jwt, Rails.application.secret_key_base, true, algorithm: "HS256")[0]

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(attacker_account.id)
      expect(returned_user.identities.find_by(provider: "github", uid: "github-victim-uid-123")).to be_present
      expect(returned_user.confirmed?).to be(true)
      expect(returned_user.valid_password?(attacker_password)).to be(false)
      expect(returned_user.encrypted_password).not_to eq(old_encrypted_password)
      expect(returned_user.confirmation_token).to be_nil
      expect(returned_user.confirmation_sent_at).to be_nil
      expect(returned_user.unconfirmed_email).to be_nil
      expect(returned_user.reset_password_token).to be_nil
      expect(returned_user.reset_password_sent_at).to be_nil
      expect(returned_user.sign_in_token).to be_nil
      expect(returned_user.sign_in_token_sent_at).to be_nil
      expect(returned_user.unlock_token).to be_nil
      expect(returned_user.remember_token).to be_present
      expect(returned_user.remember_token).not_to eq(old_remember_token)
      expect(returned_user.remember_me?(old_remember_token, Time.current)).to be(false)
      expect(Authentication::AuthToken.valid_for_user?(old_jwt_payload, returned_user)).to be(false)

      confirmation_attempt = User.confirm_by_token(old_confirmation_token)
      expect(confirmation_attempt.errors).not_to be_empty
    end

    it "rotates credentials and confirms when an unconfirmed account already has a linked identity with matching email",
       :aggregate_failures do
      unconfirmed_user = create(
        :user,
        email: shared_email,
        password: attacker_password,
        password_confirmation: attacker_password,
        confirmed_at: nil,
      )
      Identity.create!(user: unconfirmed_user, provider: "github", uid: auth_payload.uid)

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(unconfirmed_user.id)
      expect(returned_user.confirmed?).to be(true)
      expect(returned_user.valid_password?(attacker_password)).to be(false)
      expect(returned_user.confirmation_token).to be_nil
    end

    it "does not confirm an unconfirmed account with a linked identity when the provider email does not match",
       :aggregate_failures do
      unconfirmed_user = create(
        :user,
        email: shared_email,
        password: attacker_password,
        password_confirmation: attacker_password,
        confirmed_at: nil,
      )
      Identity.create!(user: unconfirmed_user, provider: "github", uid: auth_payload.uid)
      auth_payload.info.email = "different@example.com"

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(unconfirmed_user.id)
      expect(returned_user.confirmed?).to be(false)
      expect(returned_user.valid_password?(attacker_password)).to be(true)
    end

    it "preserves the password of an already-confirmed user when linking a new OAuth provider",
       :aggregate_failures do
      user_password = "legit-user-password-123"
      confirmed_user = create(
        :user,
        email: shared_email,
        password: user_password,
        password_confirmation: user_password,
        confirmed_at: 1.day.ago,
      )

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(confirmed_user.id)
      expect(returned_user.confirmed?).to be(true)
      expect(returned_user.valid_password?(user_password)).to be(true)
    end

    it "preserves the password when an already signed-in unconfirmed user connects a provider",
       :aggregate_failures do
      user_password = "signed-in-unconfirmed-pass"
      unconfirmed_user = create(
        :user,
        email: shared_email,
        password: user_password,
        password_confirmation: user_password,
        confirmed_at: nil,
      )

      returned_user = described_class.call(auth_payload, current_user: unconfirmed_user)
      returned_user.reload

      expect(returned_user.id).to eq(unconfirmed_user.id)
      expect(returned_user.confirmed?).to be(false)
      expect(returned_user.valid_password?(user_password)).to be(true)
    end

    it "rotates credentials without confirming or mutating provider handles for a suspended unconfirmed account",
       :aggregate_failures do
      suspended_unconfirmed = create(
        :user,
        email: shared_email,
        password: attacker_password,
        password_confirmation: attacker_password,
        confirmed_at: nil,
        github_username: "original_handle",
      )
      suspended_unconfirmed.add_role(:suspended)
      suspended_unconfirmed.update_columns(confirmation_token: "suspended-confirm-tok")
      auth_payload.info.nickname = "changed_handle"

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(suspended_unconfirmed.id)
      expect(returned_user.confirmed?).to be(false)
      expect(returned_user.valid_password?(attacker_password)).to be(false)
      expect(returned_user.confirmation_token).to be_nil
      expect(returned_user.github_username).to eq("original_handle")
    end

    it "accepts and confirms a pending admin invitation when claimed via OAuth", :aggregate_failures do
      invited_user = User.invite!(
        { email: shared_email, username: "invited_dev", registered: false },
        nil,
      )
      raw_invitation_token = invited_user.raw_invitation_token
      invited_user.update_columns(name: nil)

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(invited_user.id)
      expect(returned_user.confirmed?).to be(true)
      expect(returned_user.registered).to be(true)
      expect(returned_user.registered_at).to be_present
      expect(returned_user.invited_to_sign_up?).to be(false)
      expect(returned_user.invitation_accepted_at).to be_present
      expect(returned_user.name).to be_present
      expect(User.find_by_invitation_token(raw_invitation_token, true)).to be_nil
    end

    it "unlocks, rotates credentials, and confirms a locked unconfirmed account", :aggregate_failures do
      locked_unconfirmed = create(
        :user,
        email: shared_email,
        password: attacker_password,
        password_confirmation: attacker_password,
        confirmed_at: nil,
      )
      locked_unconfirmed.lock_access!(send_instructions: false)

      returned_user = described_class.call(auth_payload)
      returned_user.reload

      expect(returned_user.id).to eq(locked_unconfirmed.id)
      expect(returned_user.access_locked?).to be(false)
      expect(returned_user.confirmed?).to be(true)
      expect(returned_user.valid_password?(attacker_password)).to be(false)
    end
  end
end
