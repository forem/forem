require "test_prof/recipes/rspec/let_it_be"

RSpec.shared_context "with a featured API article" do
  # Each example rolls back its edits. Re-fetch the article so neither its
  # attributes nor cached associations carry over to the next example.
  let_it_be(:article, refind: true) do
    # Group setup runs before the per-example subforem reset.
    RequestStore.clear!
    create(:article, user: create(:user), featured: true, tags: "discuss")
  end

  let(:default_user) { article.user }
end
