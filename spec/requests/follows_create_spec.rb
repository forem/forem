require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Follows #create" do
  before_all { RequestStore.clear! }

  let_it_be(:current_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:tag) { create(:tag) }
  let(:headers) { { "Content-Type": "application/json", Accept: "application/json" } }
  let(:follow_payload) do
    {
      followable_type: "User",
      followable_id: user.id,
      verb: "follow"
    }.to_json
  end
  let(:follow_tag_payload) do
    {
      followable_type: "Tag",
      followable_id: tag.id,
      verb: "follow",
      explicit_points: -1
    }.to_json
  end

  before do
    sign_in current_user
    Settings::RateLimit.clear_cache
  end

  context "when rate limit has been hit" do
    before do
      rate_limit_checker = RateLimitChecker.new(current_user)

      allow(rate_limit_checker)
        .to receive(:user_today_follow_count)
        .and_return(Settings::RateLimit.follow_count_daily + 1)

      allow(RateLimitChecker)
        .to receive(:new)
        .and_return(rate_limit_checker)
    end

    it "returns an error for too many follows in a day" do
      post "/follows", headers: headers, params: follow_payload
      json_response = response.parsed_body

      expect(response).to have_http_status(:too_many_requests)
      expect(json_response["error"]).to eq("Daily account follow limit reached!")
    end
  end

  context "when follows" do
    it "returns followed" do
      post "/follows", headers: headers, params: follow_payload

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["outcome"]).to eq("followed")
    end

    it "updates explicit points" do
      post "/follows", headers: headers, params: follow_tag_payload

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["outcome"]).to eq("followed")
      follow = Follow.find_by(followable_id: tag.id, followable_type: "ActsAsTaggableOn::Tag")
      expect(follow.explicit_points).to eq(-1.0)
    end
  end

  it "raises a missing param error without a followable_type" do
    expect do
      post "/follows", headers: headers, params: { followable_id: user.id, verb: "follow" }.to_json
    end.to raise_error(ActionController::ParameterMissing)
    expect(current_user.following?(user)).to be(false)
  end

  it "unfollows" do
    current_user.follow(user)
    post "/follows", headers: headers,
                     params: { followable_type: "User", followable_id: user.id, verb: "unfollow" }.to_json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["outcome"]).to eq("unfollowed")
  end
end
