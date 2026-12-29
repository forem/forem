require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Moderator::UnpublishAllArticles, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:articles, refind: true) do
    create_list(:article, 3, user: user, with_tags: false, with_main_image: false)
  end
  let_it_be(:comments, refind: true) { create_list(:comment, 3, user: user, commentable: articles.sample) }

  it "unpublishes all articles, soft-deletes comments, applies frontmatter, and cleans up notifications",
     :aggregate_failures do
    allow(Notification).to receive(:remove_all_by_action_without_delay).and_call_original
    articles.each do |article|
      create(:context_notification, context: article, action: "Published")
    end

    expect do
      described_class.call(target_user_id: user.id, action_user_id: admin.id)
    end.to change { user.articles.published.size }.from(3).to(0)
      .and change { user.comments.where(deleted: false).size }.from(3).to(0)
      .and change(ContextNotification, :count).by(-3)

    articles.each(&:reload)
    expect(articles.map { |a| a.body_markdown.include?("published: false") }.uniq).to eq([true])
    expect(articles.map { |a| a.body_markdown.include?("published: true") }.uniq).to eq([false])
    articles.map(&:id).each do |id|
      attrs = { notifiable_ids: id, notifiable_type: "Article", action: "Published" }
      expect(Notification).to have_received(:remove_all_by_action_without_delay).with(attrs)
    end
  end

  it "creates audit_log records" do
    Audit::Subscribe.listen :admin_api

    expect do
      described_class.call(target_user_id: user.id, action_user_id: admin.id, listener: :admin_api)
    end.to change(AuditLog, :count).by(1)

    log = AuditLog.last
    expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
    expect(log.slug).to eq("api_user_unpublish")
    expect(log.data["action"]).to eq("api_user_unpublish")
    expect(log.user_id).to eq(admin.id)

    expect(log.data["target_article_ids"]).to match_array(articles.map(&:id))
    expect(log.data["target_comment_ids"]).to match_array(comments.map(&:id))

    Audit::Subscribe.forget :admin_api
  end

  it "creates audit_log records for admin action" do
    Audit::Subscribe.listen :moderator

    expect do
      described_class.call(target_user_id: user.id, action_user_id: admin.id, listener: :moderator)
    end.to change(AuditLog, :count).by(1)

    log = AuditLog.last
    expect(log.category).to eq(AuditLog::MODERATOR_AUDIT_LOG_CATEGORY)
    expect(log.slug).to eq("unpublish_all_articles")
    expect(log.data["action"]).to eq("unpublish_all_articles")
    expect(log.user_id).to eq(admin.id)

    Audit::Subscribe.forget :moderator
  end
end
