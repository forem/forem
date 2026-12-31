require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe BillboardEvent do
  it { is_expected.to validate_inclusion_of(:category).in_array(described_class::VALID_CATEGORIES) }

  it { is_expected.to validate_inclusion_of(:context_type).in_array(described_class::VALID_CONTEXT_TYPES) }

  describe "#unique_on_user_if_type_of_conversion_category" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:billboard) { create(:billboard) }
    let(:billboard_event) do
      build(:billboard_event, category: "signup", user: user, billboard: build_stubbed(:billboard))
    end

    it "adds an error if user has already converted a signup" do
      create(:billboard_event, category: "signup", user: user, billboard: billboard)
      billboard_event.valid?
      expect(billboard_event.errors[:user_id]).to include("has already converted")
    end

    it "adds an error if user has already converted a conversion" do
      create(:billboard_event, category: "conversion", user: user, billboard: billboard)
      billboard_event.category = "conversion"
      billboard_event.valid?
      expect(billboard_event.errors[:user_id]).to include("has already converted")
    end

    it "does not add an error if not a signup or conversion" do
      billboard_event.category = "click"
      billboard_event.valid?
      expect(billboard_event.errors[:user_id]).to be_empty
    end
  end

  describe "#only_recent_registrations" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) do
      create(:user, :without_profile, profile_image: nil, registered_at: 2.days.ago)
    end
    let(:billboard_event) do
      build(:billboard_event, category: "signup", user: user, billboard: build_stubbed(:billboard))
    end

    it "adds an error if user is not a recent registration" do
      billboard_event.valid?
      expect(billboard_event.errors[:user_id]).to include("is not a recent registration")
    end

    it "does not add an error if user is a recent registration" do
      user.update(registered_at: 23.hours.ago)
      billboard_event.valid?
      expect(billboard_event.errors[:user_id]).to be_empty
    end
  end

  describe ".add_impression_seconds" do
    context "with an impression last updated 10 seconds ago" do
      before_all { RequestStore.clear! }

      let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:billboard) { create(:billboard) }
      let_it_be(:event, refind: true) do
        create(
          :billboard_event,
          category: "impression",
          user: user,
          billboard: billboard,
          seconds_visible: 10,
          updated_at: 10.seconds.ago,
        )
      end
      let(:now) { Time.current }

      it "adds 10 seconds, touches updated_at, and returns the updated row count" do
        expect(described_class.add_impression_seconds(id: event.id, user_id: user.id, now: now)).to eq(1)
        event.reload
        expect(event.seconds_visible).to eq(20)
        expect(event.updated_at).to be_within(1.second).of(now)
      end

      it "does not update an event updated within the last 9 seconds" do
        event.update_column(:updated_at, 8.seconds.ago)
        expect(described_class.add_impression_seconds(id: event.id, user_id: user.id)).to eq(0)
        expect(event.reload.seconds_visible).to eq(10)
      end

      it "does not update another user's event" do
        expect(described_class.add_impression_seconds(id: event.id, user_id: other_user.id)).to eq(0)
        expect(described_class.add_impression_seconds(id: event.id, user_id: nil)).to eq(0)
        expect(event.reload.seconds_visible).to eq(10)
      end

      it "updates an anonymous event for any viewer" do
        event.update_column(:user_id, nil)
        expect(described_class.add_impression_seconds(id: event.id, user_id: nil)).to eq(1)
        expect(event.reload.seconds_visible).to eq(20)
      end

      it "does not update a non-impression event" do
        event.update_column(:category, "click")
        expect(described_class.add_impression_seconds(id: event.id, user_id: user.id)).to eq(0)
        expect(event.reload.seconds_visible).to eq(10)
      end

      it "returns 0 without querying for a blank id" do
        allow(described_class.connection).to receive(:exec_update).and_call_original
        expect(described_class.add_impression_seconds(id: "", user_id: user.id)).to eq(0)
        expect(described_class.connection).not_to have_received(:exec_update)
      end

      it "sends synchronous_commit off and the UPDATE as a single statement" do
        event_id = event.id
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.add_impression_seconds(id: event_id, user_id: user.id)
        end

        expect(queries.size).to eq(1)
        expect(queries.first).to start_with("SET LOCAL synchronous_commit TO OFF; UPDATE")
      end

      it "reconnects and retries once on ActiveRecord::ConnectionFailed" do
        calls = 0
        allow(described_class.connection).to receive(:reconnect!)
        allow(described_class.connection).to receive(:exec_update).and_wrap_original do |original, *args|
          calls += 1
          raise ActiveRecord::ConnectionFailed, "PG::ConnectionBad" if calls == 1

          original.call(*args)
        end

        expect(described_class.add_impression_seconds(id: event.id, user_id: user.id, now: now)).to eq(1)
        expect(described_class.connection).to have_received(:reconnect!).once
        expect(calls).to eq(2)
      end
    end

    context "when not inside a transaction" do
      self.use_transactional_tests = false

      # No records are created here: the statement runs against an id that cannot exist, so
      # there is nothing to clean up, and the implicit transaction is all that scopes SET LOCAL.
      it "does not leave synchronous_commit off on the connection" do
        connection = described_class.connection
        expect(connection.transaction_open?).to be(false)

        expect(described_class.add_impression_seconds(id: 0, user_id: nil)).to eq(0)
        expect(connection.select_value("SHOW synchronous_commit")).to eq("on")
      end
    end
  end

  describe ".create_with_async_commit" do
    before_all { RequestStore.clear! }

    let_it_be(:billboard) { create(:billboard) }

    it "strips null bytes and invalid UTF-8 from user_agent and geolocation", :aggregate_failures do
      event_id = described_class.create_with_async_commit(
        {
          billboard_id: billboard.id,
          category: "impression",
          context_type: "article",
          user_agent: "Mozilla/5.0\u0000Firefox/78.0\u0000",
          geolocation: "DE-\u0000BE"
        },
      )

      expect(event_id).to be_present
      event = described_class.find(event_id)
      expect(event.user_agent).to eq("Mozilla/5.0Firefox/78.0")
      expect(event.geolocation).to eq("DE-BE")

      binary_event_id = described_class.create_with_async_commit(
        {
          billboard: billboard,
          category: "impression",
          context_type: "home",
          user_agent: "caf\xC3\xA9\xFF\x00".b,
          geolocation: "US\xFF\x00".force_encoding(Encoding::UTF_8)
        },
      )

      expect(binary_event_id).to be_present
      binary_event = described_class.find(binary_event_id)
      expect(binary_event.user_agent).to eq("café")
      expect(binary_event.geolocation).to eq("US")
    end

    it "strips null bytes on standard model creation without mutating caller strings", :aggregate_failures do
      raw_ua = "Agent\u0000/1.0"
      raw_geo = "US\u0000-NY"

      event = described_class.create!(
        billboard: billboard,
        category: "impression",
        context_type: "home",
        user_agent: raw_ua,
        geolocation: raw_geo,
      )

      expect(event.user_agent).to eq("Agent/1.0")
      expect(event.geolocation).to eq("US-NY")
      expect(raw_ua).to eq("Agent\u0000/1.0")
      expect(raw_geo).to eq("US\u0000-NY")
    end
  end
end
