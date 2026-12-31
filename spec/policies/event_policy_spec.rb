require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe EventPolicy do
  let_it_be(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:unrestricted_event_admin) do
    create(:user, :without_profile, profile_image: nil).tap do |u|
      u.add_role(:single_resource_admin, Event)
    end
  end
  let_it_be(:regular_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:restricted_admins_by_clauses) do
    [[], %w[publish], %w[delete]].index_with do |clauses|
      create(:user, :without_profile, profile_image: nil).tap do |u|
        u.add_role(:single_resource_admin, Event)
        SubPermissions.update_grant(
          user: u,
          resource_type: "Event",
          sub_permissions: SubPermissions.build(allow: clauses),
        )
      end
    end
  end

  def restricted_event_admin(*clauses)
    restricted_admins_by_clauses.fetch(clauses)
  end

  describe "full-access roles (super_admin, admin, unrestricted Event admin)" do
    it "allows every sub-permission clause and high-impact action", :aggregate_failures do
      published_event = create(:event, published: true, broadcast_config: :global_broadcast)
      embed_page = build(:page, event: published_event, template: Page::EMBED_HTML_TEMPLATE)

      [super_admin, admin, unrestricted_event_admin].each do |actor|
        policy = described_class.new(actor, published_event)
        expect(policy.can_publish?).to be(true)
        expect(policy.can_delete?).to be(true)
        expect(policy.can_elevate?).to be(true)
        expect(policy.can_broadcast?).to be(true)
        expect(policy.can_manage_embed_pages?).to be(true)
        expect(policy.can_view_signups?).to be(true)
        expect(policy.missing_sub_permissions(:destroy)).to be_empty
        expect(policy.missing_sub_permissions(:end_broadcast)).to be_empty
        expect(policy.missing_sub_permissions(:view_signups)).to be_empty
        expect(policy.missing_sub_permissions(:preview_embed_html)).to be_empty
        expect(policy.missing_sub_permissions(:manage_membership)).to be_empty
        expect(policy.missing_sub_permissions(:manage_page, page: embed_page)).to be_empty
      end
    end
  end

  describe "restricted Event admin with empty allow list (draft-safe baseline)" do
    let(:actor) { restricted_event_admin }

    it "allows creating and editing unpublished draft events with non-gated fields", :aggregate_failures do
      draft = build(:event, published: false, elevated: false, priority_elevation: false,
                            broadcast_config: :no_broadcast, manual_broadcast_end: false,
                            delegate_to_page: false, page_id: nil)
      expect(described_class.new(actor, draft).missing_sub_permissions(:save)).to be_empty

      persisted_draft = create(:event, published: false)
      persisted_draft.assign_attributes(title: "Updated Draft", description: "New copy", allow_articles: true)
      expect(described_class.new(actor, persisted_draft).missing_sub_permissions(:save)).to be_empty
    end

    it "allows pure unpublish take-down of a live event without publish clause", :aggregate_failures do
      live_event = create(:event, published: true, broadcast_config: :global_broadcast,
                                  elevated: true, tag_list: "ruby, rails")
      live_event.assign_attributes(
        published: false,
        tag_list: "ruby, rails",
        data: live_event.data.merge("location" => ""),
      )

      expect(described_class.new(actor, live_event).missing_sub_permissions(:save)).to be_empty

      # Dropping an existing data key (e.g., chat_url) is caught as a real mutation
      live_event.reload
      live_event.assign_attributes(published: false, data: { "location" => "" })
      expect(described_class.new(actor, live_event).missing_sub_permissions(:save)).to eq(%w[publish broadcast])
    end

    it "rejects combining unpublish with other edits on a published event" do
      live_event = create(:event, published: true)
      live_event.assign_attributes(published: false, title: "Sneaky Edit")

      expect(described_class.new(actor, live_event).missing_sub_permissions(:save)).to eq(%w[publish])
    end

    it "gates publish, elevate, broadcast, and manage_embed_pages on create", :aggregate_failures do
      page = build_stubbed(:page)
      event = build(
        :event,
        published: true,
        elevated: true,
        priority_elevation: true,
        broadcast_config: :global_broadcast,
        manual_broadcast_end: true,
        delegate_to_page: true,
        page_id: page.id,
      )

      expect(described_class.new(actor, event).missing_sub_permissions(:save))
        .to eq(%w[publish elevate broadcast manage_embed_pages])
    end

    it "detects tag_list, image removal, and hierarchy edits on published events", :aggregate_failures do
      published = create(:event, published: true, tag_list: "ruby")

      published.tag_list = "ruby, python"
      expect(described_class.new(actor, published).missing_sub_permissions(:save)).to eq(%w[publish])

      published.reload
      published.remove_cover_image = "1"
      expect(described_class.new(actor, published).missing_sub_permissions(:save)).to eq(%w[publish])

      published.reload
      published.remove_banner_image = "1"
      expect(described_class.new(actor, published).missing_sub_permissions(:save)).to eq(%w[publish])

      published.reload
      expect(described_class.new(actor, published).missing_sub_permissions(:save, hierarchy_changed: true))
        .to eq(%w[publish])
    end

    it "requires publish when attaching a draft to a published parent, but allows draft-to-draft",
       :aggregate_failures do
      published_parent = create(:event, published: true)
      draft_parent = create(:event, published: false)
      draft_child = build(:event, published: false)

      pub_ctx = described_class.hierarchy_context_for(draft_child, parent_ids: [published_parent.id])
      expect(described_class.new(actor, draft_child).missing_sub_permissions(:save, **pub_ctx))
        .to eq(%w[publish])

      draft_ctx = described_class.hierarchy_context_for(draft_child, parent_ids: [draft_parent.id])
      expect(described_class.new(actor, draft_child).missing_sub_permissions(:save, **draft_ctx))
        .to be_empty
    end

    it "protects active broadcast events from content edits without broadcast clause", :aggregate_failures do
      broadcast_draft = create(:event, published: false, broadcast_config: :tagged_broadcast, type_of: :live_stream)
      broadcast_draft.assign_attributes(title: "Injected Billboard Copy")

      expect(described_class.new(actor, broadcast_draft).missing_sub_permissions(:save)).to eq(%w[broadcast])

      broadcast_draft.reload
      broadcast_draft.assign_attributes(broadcast_config: :no_broadcast)
      expect(described_class.new(actor, broadcast_draft).missing_sub_permissions(:save)).to be_empty
    end

    it "gates destroy, end_broadcast, view_signups, preview_embed_html, memberships, and pages", :aggregate_failures do
      draft = create(:event, published: false)
      published = create(:event, published: true)
      markdown_page = build(:page, event: draft, template: "full_within_layout")
      embed_page = build(:page, event: draft, template: Page::EMBED_HTML_TEMPLATE)

      expect(described_class.new(actor, draft).missing_sub_permissions(:destroy)).to eq(%w[delete])
      expect(described_class.new(actor, published).missing_sub_permissions(:end_broadcast)).to eq(%w[broadcast])
      expect(described_class.new(actor, published).missing_sub_permissions(:view_signups)).to eq(%w[view_signups])
      expect(described_class.new(actor, draft).missing_sub_permissions(:preview_embed_html))
        .to eq(%w[manage_embed_pages])

      expect(described_class.new(actor, draft).missing_sub_permissions(:manage_membership)).to be_empty
      expect(described_class.new(actor, published).missing_sub_permissions(:manage_membership)).to eq(%w[publish])

      expect(described_class.new(actor, draft).missing_sub_permissions(:manage_page, page: markdown_page)).to be_empty
      expect(described_class.new(actor, draft).missing_sub_permissions(:manage_page, page: embed_page))
        .to eq(%w[manage_embed_pages])
      expect(described_class.new(actor, published).missing_sub_permissions(:manage_page, page: markdown_page))
        .to eq(%w[publish])
      expect(described_class.new(actor, published).missing_sub_permissions(:manage_page, page: embed_page))
        .to eq(%w[manage_embed_pages publish])
    end
  end

  describe "individual clauses unlock only their dedicated capabilities" do
    it "allows publish-only admin to edit an already-elevated published event without elevate", :aggregate_failures do
      publisher = restricted_event_admin("publish")
      elevated_live = create(:event, published: true, elevated: true, priority_elevation: true)

      elevated_live.assign_attributes(title: "Updated Title")
      expect(described_class.new(publisher, elevated_live).missing_sub_permissions(:save)).to be_empty

      expect(described_class.new(publisher, elevated_live).missing_sub_permissions(:destroy)).to eq(%w[delete])
      expect(described_class.new(publisher, elevated_live).missing_sub_permissions(:view_signups))
        .to eq(%w[view_signups])
      expect(described_class.new(publisher, elevated_live).missing_sub_permissions(:end_broadcast))
        .to eq(%w[broadcast])
    end

    it "requires elevate specifically when turning on priority_elevation on an already-elevated event" do
      publisher = restricted_event_admin("publish")
      elevated_live = create(:event, published: true, elevated: true, priority_elevation: false)
      elevated_live.assign_attributes(priority_elevation: true)

      expect(described_class.new(publisher, elevated_live).missing_sub_permissions(:save)).to eq(%w[elevate])
    end

    it "allows delete-only admin to destroy events without granting other clauses", :aggregate_failures do
      deleter = restricted_event_admin("delete")
      event = create(:event, published: true)

      expect(described_class.new(deleter, event).missing_sub_permissions(:destroy)).to be_empty
      expect(described_class.new(deleter, event).can_publish?).to be(false)
      expect(described_class.new(deleter, event).can_broadcast?).to be(false)
    end

    it "denies regular users all sub-permissions" do
      event = create(:event, published: false)
      policy = described_class.new(regular_user, event)

      expect(policy.create?).to be(false)
      expect(policy.can_publish?).to be(false)
      expect(policy.can_delete?).to be(false)
    end
  end
end
