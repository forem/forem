require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Follows #bulk_show" do
  before_all { RequestStore.clear! }

  let_it_be(:current_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:followed_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:not_followed_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:follow_back_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:mutual_follow_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:followable_type) { "User" }

  context "when ids are present" do
    before_all do
      # current_user follows…
      current_user.follow(followed_user)
      current_user.follow(mutual_follow_user)

      # …and is followed by…
      follow_back_user.follow(current_user)
      mutual_follow_user.follow(current_user)
    end

    before { sign_in current_user }

    it "returns correct following values" do
      ids = [
        followed_user.id,
        not_followed_user.id,
        current_user.id,
        follow_back_user.id,
        mutual_follow_user.id,
      ]

      get bulk_show_follows_path,
          params: { ids: ids, followable_type: followable_type }

      body = response.parsed_body
      expect(body[current_user.id.to_s]).to eq("self")
      expect(body[followed_user.id.to_s]).to eq("true")
      expect(body[not_followed_user.id.to_s]).to eq("false")
      expect(body[follow_back_user.id.to_s]).to eq("follow-back")
      expect(body[mutual_follow_user.id.to_s]).to eq("mutual")
    end

    it "raises RecordNotFound for ids that do not belong to a user (unchanged from before batching)" do
      missing_id = User.maximum(:id).to_i + 1

      expect do
        get bulk_show_follows_path, params: { ids: [missing_id], followable_type: followable_type }
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "loads the followed-back candidates in a single users query" do
      ids = [followed_user.id, not_followed_user.id, follow_back_user.id, mutual_follow_user.id]
      user_queries = []
      callback = lambda do |*, payload|
        user_queries << payload[:sql] if payload[:sql].match?(/FROM "users" WHERE "users"."id" IN/)
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get bulk_show_follows_path, params: { ids: ids, followable_type: followable_type }
      end

      expect(user_queries.size).to eq(1)
      expect(user_queries.first).not_to include('SELECT "users".*')
    end

    it "computes uncached follow checks in a single follows query" do
      ids = [followed_user.id, not_followed_user.id, follow_back_user.id, mutual_follow_user.id]
      follow_queries = []
      callback = lambda do |*, payload|
        follow_queries << payload[:sql] if payload[:sql].include?('FROM "follows"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get bulk_show_follows_path, params: { ids: ids, followable_type: followable_type }
      end

      expect(follow_queries.size).to eq(1)
      expect(follow_queries.grep(/COUNT/)).to be_empty
      expect(response.parsed_body.values).to eq(%w[true false follow-back mutual])
    end

    it "batches non-User followable checks into one target query and one follows query" do
      followed_subforem = create(:subforem)
      unfollowed_subforem = create(:subforem)
      current_user.follow(followed_subforem)
      ids = [followed_subforem.id, unfollowed_subforem.id]
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get bulk_show_follows_path, params: { ids: ids, followable_type: "Subforem" }
      end

      expect(queries.grep(/SELECT "subforems"\."id" FROM "subforems"/)).to contain_exactly(
        a_string_including('WHERE "subforems"."id" IN'),
      )
      expect(queries.grep(/FROM "follows"/)).to contain_exactly(a_string_including('AND "follows"."followable_id" IN'))
      expect(queries.grep(/COUNT/)).to be_empty
      expect(response.parsed_body).to eq(followed_subforem.id.to_s => "true", unfollowed_subforem.id.to_s => "false")
    end

    it "resolves Tag follows using ActsAsTaggableOn::Tag polymorphic base_class and populates shared cache" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      followed_tag = create(:tag)
      unfollowed_tag = create(:tag)
      current_user.follow(followed_tag)

      get bulk_show_follows_path, params: { ids: [followed_tag.id, unfollowed_tag.id], followable_type: "Tag" }

      expect(response.parsed_body).to eq(followed_tag.id.to_s => "true", unfollowed_tag.id.to_s => "false")

      get "/follows/#{followed_tag.id}", params: { followable_type: "Tag" }
      expect(response.body).to eq("true")
    end

    it "raises RecordNotFound for nonexistent non-User followable ids" do
      missing_id = Subforem.maximum(:id).to_i + 1
      expect do
        get bulk_show_follows_path, params: { ids: [missing_id], followable_type: "Subforem" }
      end.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  it "without ids raises a missing param error" do
    sign_in current_user
    expect { get bulk_show_follows_path, params: { followable_type: followable_type } }
      .to raise_error(ActionController::ParameterMissing)
  end

  it "rejects unless logged-in" do
    sign_out current_user
    get bulk_show_follows_path, params: { ids: [], followable_type: followable_type }

    expect(response.body).to eq("not-logged-in")
  end

  it "rejects a retained session after the user's password changes" do
    sign_in current_user
    get bulk_show_follows_path, params: { ids: [followed_user.id], followable_type: followable_type }
    expect(response).to have_http_status(:ok)

    User.where(id: current_user.id).update_all(
      encrypted_password: "$2a$10$newpasswordsaltandhashvalue1234567890123456789012",
    )

    get bulk_show_follows_path, params: { ids: [followed_user.id], followable_type: followable_type }
    expect(response.body).to eq("not-logged-in")
  end

  it "bounds the ids array to FollowsController::MAX_BULK_FOLLOW_IDS" do
    sign_in current_user
    missing_id = User.maximum(:id).to_i + 100
    ids = Array.new(FollowsController::MAX_BULK_FOLLOW_IDS, followed_user.id) + [missing_id]

    get bulk_show_follows_path, params: { ids: ids, followable_type: followable_type }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(followed_user.id.to_s => "false")
  end
end
