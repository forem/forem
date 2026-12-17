require "test_prof/recipes/rspec/let_it_be"

RSpec.shared_context "with a signed-in super admin for events" do
  # Group setup precedes the per-example subforem reset. Re-fetch the user
  # for each login so cached roles and associations stay local to the example.
  let_it_be(:super_admin, refind: true) do
    RequestStore.clear!
    create(:user, :super_admin)
  end

  before do
    # Match the loaded roles left by the factory's :super_admin trait.
    super_admin.roles.load
    login_as(super_admin)
  end
end
