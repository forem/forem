require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AuditLog::UnpublishAllsQuery, type: :query do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

  describe "::call" do
    context "when audit_log exists" do
      let_it_be(:audit_log) do
        create(:audit_log, slug: "unpublish_all_articles",
                           data: { target_user_id: user.id, target_article_ids: [article.id] })
      end

      it "has articles and audit_log in the result" do
        res = described_class.call(user.id)
        expect(res.target_articles).to eq([article])
        expect(res.target_comments).to eq([])
        expect(res.audit_log).to eq(audit_log)
      end

      it "exists? when data requested" do
        res = described_class.call(user.id)
        expect(res.exists?).to be true
      end

      it "exists? when exists requested" do
        res = described_class.new(user.id).exists?
        expect(res.exists?).to be true
      end
    end

    it "doesn't exist when there is no related audit_log and asked for data" do
      res = described_class.call(user.id)
      expect(res.exists?).to be false
    end

    it "doesn't exist when there is no related audit_log and asked for exists?" do
      res = described_class.new(user.id).exists?
      expect(res.exists?).to be false
    end

    it "matches audit logs that stored target_user_id as a string" do
      audit_log = create(:audit_log, slug: "api_user_unpublish", data: { target_user_id: user.id.to_s })

      expect(described_class.new(user.id).exists?.exists?).to be true
      expect(described_class.call(user.id).audit_log).to eq(audit_log)
    end

    it "ignores other users' logs and unrelated slugs" do
      create(:audit_log, slug: "unpublish_all_articles", data: { target_user_id: user.id + 1 })
      create(:audit_log, slug: "banish", data: { target_user_id: user.id })

      expect(described_class.new(user.id).exists?.exists?).to be false
      expect(described_class.call(user.id).audit_log).to be_nil
    end
  end

  describe "query plan" do
    it "is served by the partial target_user_id expression index" do
      plan = AuditLog.transaction do
        AuditLog.connection.execute("SET LOCAL enable_seqscan = off")
        AuditLog.connection.execute("SET LOCAL enable_bitmapscan = off")
        sql = described_class.new(user.id).__send__(:scope).select(1).limit(1).to_sql
        AuditLog.connection.select_values("EXPLAIN #{sql}").join("\n")
      end

      expect(plan).to include("index_audit_logs_on_unpublish_all_target_user_id")
    end
  end
end
