require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::ResolveSpamReports, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:article2, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:article3, refind: true) { create(:article, user: user2, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: user, commentable: article2) }
  let_it_be(:comment2, refind: true) { create(:comment, user: user, commentable: article) }

  it "doesn't fail when user has no reports" do
    described_class.call(user)
  end

  def spam_report(url)
    create(:feedback_message, category: "spam", status: "Open", reported_url: url)
  end

  context "with reports" do
    let_it_be(:rep, refind: true) { spam_report(user.path) }
    let_it_be(:rep2, refind: true) { spam_report(URL.url(user.path)) }
    let_it_be(:a_rep, refind: true) { spam_report(article.path) }
    let_it_be(:a_rep2, refind: true) { spam_report(URL.url(article2.path)) }
    let_it_be(:c_rep, refind: true) { spam_report(comment.path) }
    let_it_be(:c_rep2, refind: true) { spam_report(URL.url(comment2.path)) }

    it "updates statused of the user's profile, article and comment reports", :aggregate_failures do
      described_class.call(user)
      expect(rep.reload.status).to eq("Resolved")
      expect(rep2.reload.status).to eq("Resolved")
      expect(a_rep.reload.status).to eq("Resolved")
      expect(a_rep2.reload.status).to eq("Resolved")
      expect(c_rep.reload.status).to eq("Resolved")
      expect(c_rep2.reload.status).to eq("Resolved")
    end

    it "doesn't update non-spam reports" do
      other_rep = create(:feedback_message, category: "other", status: "Open", reported_url: user.path)
      harassment_rep = create(:feedback_message, category: "harassment", status: "Open",
                                                 reported_url: URL.url(article.path))
      described_class.call(user)
      expect(other_rep.reload.status).to eq("Open")
      expect(harassment_rep.reload.status).to eq("Open")
    end

    it "doesn't update non-abuse feedback messages" do
      non_abuse_rep = create(:feedback_message, feedback_type: "bug-reports", category: "spam", status: "Open",
                                                reported_url: user.path)
      described_class.call(user)
      expect(non_abuse_rep.reload.status).to eq("Open")
    end

    it "doesn't update other users reports" do
      u2_rep = spam_report(URL.url(user2.path))
      a3_rep = spam_report(article3.path)
      described_class.call(user)
      expect(u2_rep.reload.status).to eq("Open")
      expect(a3_rep.reload.status).to eq("Open")
    end

    it "resolves spam reports matched by offender_id or polymorphic target even when URL differs",
       :aggregate_failures do
      offender_rep = create(:feedback_message, category: "spam", status: "Open",
                                               offender: user, reported_url: "https://dev.to/old-handle?ref=1")
      poly_article_rep = create(:feedback_message, category: "spam", status: "Open",
                                                   reported: article, reported_url: "https://dev.to/renamed/slug")
      poly_comment_rep = create(:feedback_message, category: "spam", status: "Open",
                                                   reported: comment, reported_url: "https://dev.to/renamed/comment/x")
      already_invalid = create(:feedback_message, category: "spam", status: "Invalid",
                                                  offender: user, reported_url: "https://dev.to/other-invalid")

      described_class.call(user)

      expect(offender_rep.reload.status).to eq("Resolved")
      expect(poly_article_rep.reload.status).to eq("Resolved")
      expect(poly_comment_rep.reload.status).to eq("Resolved")
      expect(already_invalid.reload.status).to eq("Invalid")
    end

    it "does not resolve prefix-matching usernames" do
      similar_user = create(:user, :without_profile, profile_image: nil, username: "#{user.username}extra")
      similar_rep = spam_report(URL.url(similar_user.path))

      described_class.call(user)

      expect(similar_rep.reload.status).to eq("Open")
    end

    it "skips blank article paths instead of resolving reports on the root URL" do
      article.update_column(:path, nil)
      root_rep = spam_report(URL.url)

      described_class.call(user)

      expect(root_rep.reload.status).to eq("Open")
    end

    it "does not resolve another user's linked report when a profile URL is reused", :aggregate_failures do
      linked_other_rep = create(:feedback_message, category: "spam", status: "Open",
                                                   offender: user2, reported: user2,
                                                   reported_url: URL.url(user.path))
      unlinked_url_rep = create(:feedback_message, category: "spam", status: "Open",
                                                   reported_url: URL.url(user.path))
      unlinked_url_rep.update_columns(offender_id: nil, reported_type: nil, reported_id: nil)

      described_class.call(user)

      expect(linked_other_rep.reload.status).to eq("Open")
      expect(unlinked_url_rep.reload.status).to eq("Resolved")
    end

    it "leaves ambiguous copied comment-anchor reports open when resolving the article author" do
      other_comment = create(:comment, user: user2, commentable: article)
      anchor_url = URL.fragment_comment(other_comment, path: article.path)
      anchor_rep = create(:feedback_message, category: "spam", status: "Open",
                                             reported: article, offender: user, reported_url: anchor_url)

      described_class.call(user)

      expect(anchor_rep.reload.status).to eq("Open")
    end
  end
end
