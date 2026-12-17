require "rails_helper"

RSpec.describe Credits::Ledger do
  let(:user) { create(:user) }

  describe ".call" do
    it "resolves purchases by type in order, handles deleted purchases, and lumps unattributed credits",
       :aggregate_failures do
      article1 = create(:article, user: user)
      article2 = create(:article, user: user)
      org = create(:organization)
      t1 = 3.hours.ago.change(usec: 0)
      t2 = 2.hours.ago.change(usec: 0)
      t3 = 1.hour.ago.change(usec: 0)

      create_list(:credit, 2, user: user, spent: true, spent_at: t1, purchase: article1)
      create(:credit, user: user, spent: true, spent_at: t2, purchase: article2)
      create(:credit, user: user, spent: true, spent_at: t3, purchase_type: "Article", purchase_id: 999_999_999)
      create_list(:credit, 3, user: user, spent: true, spent_at: t2, purchase: org)
      create_list(:credit, 2, user: user, spent: true, spent_at: t1, purchase: nil)
      create(:credit, user: user, spent: false, purchase: article1)

      ledger = described_class.call(user)
      items = ledger[[User.name, user.id]]

      expect(items.size).to eq(5)
      expect(items[0].purchase).to be_nil
      expect(items[0].cost).to eq(1)
      expect(items[0].purchased_at).to be_within(1.second).of(t3)

      expect(items[1].purchase).to eq(article2)
      expect(items[1].cost).to eq(1)
      expect(items[1].purchased_at).to be_within(1.second).of(t2)

      expect(items[2].purchase).to eq(article1)
      expect(items[2].cost).to eq(2)
      expect(items[2].purchased_at).to be_within(1.second).of(t1)

      expect(items[3].purchase).to eq(org)
      expect(items[3].cost).to eq(3)
      expect(items[3].purchased_at).to be_within(1.second).of(t2)

      expect(items[4].purchase).to be_nil
      expect(items[4].cost).to eq(2)
      expect(items[4].purchased_at).to be_nil
    end

    it "builds separate ledgers for organizations where the user is an admin", :aggregate_failures do
      org_admin = create(:user, :org_admin)
      org = org_admin.organizations.first
      article = create(:article, user: org_admin)

      create_list(:credit, 4, organization: org, spent: true, spent_at: 1.hour.ago, purchase: article)

      ledger = described_class.call(org_admin)

      expect(ledger[[User.name, org_admin.id]]).to eq([])
      org_items = ledger[[Organization.name, org.id]]
      expect(org_items.size).to eq(1)
      expect(org_items.first.purchase).to eq(article)
      expect(org_items.first.cost).to eq(4)
    end
  end
end
