require "rails_helper"

RSpec.describe Organizations::Delete, type: :service do
  let(:org) { create(:organization) }
  let(:org_id) { org.id }

  it "deletes an organization" do
    described_class.call(org)
    expect(Organization.find_by(id: org_id)).to be_nil
  end

  it "deletes notifications in bounded batches" do
    create_list(:notification, 5, organization_id: org_id)
    expect(Notification.where(organization_id: org_id).count).to eq(5)

    allow(BulkSqlDelete).to receive(:delete_in_batches).and_call_original
    described_class.call(org)

    expect(Notification.where(organization_id: org_id).count).to eq(0)
    expect(BulkSqlDelete).to have_received(:delete_in_batches).with(
      a_string_including("WHERE organization_id = #{org_id} LIMIT #{described_class::NOTIFICATIONS_BATCH_SIZE}"),
    )
  end

  it "deletes an organization with zero members" do
    expect(org.organization_memberships.count).to eq(0)
    described_class.call(org)
    expect(Organization.find_by(id: org_id)).to be_nil
  end

  it "destroys embed_html pages owned by the organization instead of leaving orphaned rows" do
    embed_page = create(
      :page,
      organization: org,
      slug: "#{org.slug}/embed/widget",
      template: Page::EMBED_HTML_TEMPLATE,
      body_markdown: nil,
      body_html: "<p>Widget</p>",
    )

    described_class.call(org)

    expect(Organization.find_by(id: org_id)).to be_nil
    expect(Page.exists?(embed_page.id)).to be(false)
  end

  context "with events" do
    let!(:event) { create(:event, organization: org) }

    it "nullifies organization_id on events and deletes the organization" do
      described_class.call(org)

      expect(Organization.find_by(id: org_id)).to be_nil
      expect(event.reload.organization_id).to be_nil
    end
  end

  context "with credits" do
    let!(:article) { create(:article, organization_id: org_id) }
    let!(:notification) { create(:notification, organization_id: org_id) }

    before { Credit.add_to(org, 1) }

    it "raises RecordNotDestroyed without removing notifications or clearing article cached_organization" do
      expect { described_class.call(org) }.to raise_error(ActiveRecord::RecordNotDestroyed)

      expect(Organization.exists?(id: org_id)).to be(true)
      expect(Notification.exists?(id: notification.id)).to be(true)
      expect(article.reload.cached_organization.name).to eq(org.name)
    end
  end

  context "with articles" do
    let!(:article) { create(:article, organization_id: org_id) }

    it "syncs articles" do
      expect(article.cached_organization.name).to eq(org.name)
      described_class.call(org)
      article.reload
      expect(article.cached_organization).to be_nil
    end

    it "removes the organization name from the .reading_list_document after destroy", :aggregate_failures do
      org.update(name: "ACME")

      sidekiq_perform_enqueued_jobs(only: Organizations::SaveArticleWorker)

      expect(article.reload.reading_list_document).to include("acme")
      expect(article.cached_organization.name).to eq("ACME")

      described_class.call(org)

      expect(article.reload.reading_list_document).not_to include("acme")
    end
  end
end
