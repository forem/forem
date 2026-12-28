require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Feeds::ResolveAuthor do
  before_all { RequestStore.clear! }

  let_it_be(:feed_owner, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let(:feed_source) { build(:feed_source, user: feed_owner) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  before do
    allow(Feeds::ValidateUrl).to receive(:call).and_return(true)
  end

  def item_with_author(author_string)
    Class.new do
      attr_reader :author

      def initialize(author)
        @author = author
      end
    end.new(author_string)
  end

  describe ".call" do
    context "when feed source has an organization" do
      let_it_be(:owner_membership) do
        create(:organization_membership, user: feed_owner, organization: organization, type_of_user: "admin")
      end
      let(:feed_source) { build(:feed_source, user: feed_owner, organization: organization) }

      it "resolves authors by email or name among active org members only", :aggregate_failures do
        alice = create(:user, name: "Alice Johnson", email: "alice@example.com")
        bob = create(:user, name: "Bob Smith", email: "bob@example.com")
        create(:organization_membership, user: alice, organization: organization)
        create(:organization_membership, user: bob, organization: organization)
        create(:user, name: "Olivia Outsider", email: "outsider@example.com")

        resolve = ->(author) { described_class.call(item_with_author(author), feed_source) }

        # plain email
        expect(resolve.call("alice@example.com")).to eq(alice)
        # email extracted from "Name <email>" when the name matches nobody
        expect(resolve.call("Robert S. <bob@example.com>")).to eq(bob)
        # plain name
        expect(resolve.call("Alice Johnson")).to eq(alice)
        # unknown email stripped, then matched by name
        expect(resolve.call("Bob Smith <unknown@example.org>")).to eq(bob)
        # users outside the organization are never matched by name or email
        expect(resolve.call("Olivia Outsider")).to eq(feed_owner)
        expect(resolve.call("outsider@example.com")).to eq(feed_owner)
      end

      it "falls back to feed owner when configured default author is no longer an active org member" do
        pending_user = create(:user)
        create(:organization_membership, user: pending_user, organization: organization, type_of_user: "pending")
        feed_source.author = pending_user

        item = item_with_author("Unknown Person")
        result = described_class.call(item, feed_source)
        expect(result).to eq(feed_owner)
      end
    end

    context "when feed source has an organization and owner is a non-admin member" do
      let(:feed_source) do
        create(:organization_membership, user: feed_owner, organization: organization, type_of_user: "member")
        build(:feed_source, user: feed_owner, organization: organization)
      end

      it "never resolves other members and ignores a stale default author", :aggregate_failures do
        other_member = create(:user, name: "Org Admin", email: "admin@example.com")
        create(:organization_membership, user: other_member, organization: organization, type_of_user: "admin")
        stale_author = create(:user)
        create(:organization_membership, user: stale_author, organization: organization, type_of_user: "member")

        expect(described_class.call(item_with_author("admin@example.com"), feed_source)).to eq(feed_owner)
        expect(described_class.call(item_with_author("Org Admin"), feed_source)).to eq(feed_owner)

        feed_source.author = stale_author
        expect(described_class.call(item_with_author("Unknown Person"), feed_source)).to eq(feed_owner)
      end
    end

    context "when feed source has no organization" do
      it "matches only the feed owner and ignores a legacy third-party author", :aggregate_failures do
        feed_owner.update!(name: "Different Name")
        other_user = create(:user, name: "Same Name", email: "other@example.com")

        resolve = ->(author) { described_class.call(item_with_author(author), feed_source) }

        expect(resolve.call(feed_owner.email)).to eq(feed_owner)
        expect(resolve.call("Different Name")).to eq(feed_owner)
        # a different user with a matching name or email is never chosen
        expect(resolve.call("Same Name")).to eq(feed_owner)
        expect(resolve.call("other@example.com")).to eq(feed_owner)

        # legacy sources with a third-party author_user_id still fall back to the owner
        feed_source.author = other_user
        expect(resolve.call("Unknown Person")).to eq(feed_owner)
      end

      it "resolves against preloaded feed_source.user in memory without issuing User SQL queries" do
        persisted_source = create(:feed_source, user: feed_owner)
        loaded_source = Feeds::Source.includes(:user).find(persisted_source.id)
        item = item_with_author("#{feed_owner.name} <#{feed_owner.email}>")

        allow(User).to receive(:where).and_call_original
        result = described_class.call(item, loaded_source)
        expect(result).to eq(feed_owner)
        expect(User).not_to have_received(:where)
      end
    end

    context "when RSS author does not match any user" do
      it "falls back to feed source default author for an org-scoped feed" do
        default_author = create(:user)
        create(:organization_membership, user: feed_owner, organization: organization, type_of_user: "admin")
        create(:organization_membership, user: default_author, organization: organization, type_of_user: "member")
        org_feed_source = build(:feed_source, user: feed_owner, organization: organization, author: default_author)

        item = item_with_author("Unknown Person")
        result = described_class.call(item, org_feed_source)
        expect(result).to eq(default_author)
      end

      it "falls back to feed source owner when no default author" do
        item = item_with_author("Unknown Person")
        result = described_class.call(item, feed_source)
        expect(result).to eq(feed_owner)
      end
    end

    context "when RSS item has no usable author" do
      # Blank authors short-circuit to the fallback without any User lookup,
      # so no persisted records are needed.
      let(:feed_owner) { build_stubbed(:user) }

      it "returns feed source effective author for nil, blank, or missing author", :aggregate_failures do
        expect(described_class.call(item_with_author(nil), feed_source)).to eq(feed_owner)
        expect(described_class.call(item_with_author("  "), feed_source)).to eq(feed_owner)
        expect(described_class.call(Object.new, feed_source)).to eq(feed_owner)
      end
    end

    context "with Medium-style dc:creator author names (regression for #22953)" do
      it "does not misattribute to a same-named user on an unrelated feed" do
        # Medium feeds always include dc:creator with the author's display name.
        # Before the scoping fix, a name collision would silently assign the
        # article to an unrelated platform user.
        _colliding_user = create(:user, name: "Vaidehi Joshi")
        feed_owner.update!(name: "Different Person")
        item = item_with_author("Vaidehi Joshi")

        result = described_class.call(item, feed_source)
        expect(result).to eq(feed_owner)
      end

      it "matches the correct org member when names collide across orgs" do
        create(:organization_membership, user: feed_owner, organization: organization, type_of_user: "admin")
        org_feed_source = build(:feed_source, user: feed_owner, organization: organization)

        org_member = create(:user, name: "Vaidehi Joshi")
        create(:organization_membership, user: org_member, organization: organization)

        _other_user_same_name = create(:user, name: "Vaidehi Joshi")

        item = item_with_author("Vaidehi Joshi")
        result = described_class.call(item, org_feed_source)
        expect(result).to eq(org_member)
      end
    end
  end
end
