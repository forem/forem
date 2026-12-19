require "test_prof/recipes/rspec/let_it_be"

RSpec.shared_context "with a published article for notices" do |with_organization: false, with_author_profile: false|
  # Group setup precedes the per-example subforem reset. Re-read each record
  # after rollback so roles, publication state and notice counts stay local.
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    with_author_profile ? create(:user, profile_image: nil) : create(:user, :without_profile, profile_image: nil)
  end

  let_it_be(:organization, refind: true) { create(:organization) if with_organization }

  let_it_be(:article, refind: true) do
    create(:article, user: author, organization: organization, with_tags: false, with_main_image: false)
  end
end

RSpec.shared_context "with a site admin for notices" do
  let_it_be(:admin, refind: true) do
    RequestStore.clear!
    create(:user, :admin, :without_profile, profile_image: nil)
  end
end
