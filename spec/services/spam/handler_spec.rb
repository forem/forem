require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Spam::Handler, type: :service do
  def create(name, *traits, **options)
    return super(:user, *lightweight_user_traits(traits), profile_image: nil, **options) if name == :user

    case name
    when :article
      options = { with_tags: false, with_main_image: false }.merge(options)
      options[:user] ||= create(:user) unless options.key?(:user_id)
    when :published_article
      options = { tag_list: "" }.merge(options)
      options[:user] ||= create(:user) unless options.key?(:user_id)
    when :comment
      options = options.dup
      options[:user] ||= create(:user) unless options.key?(:user_id)
      options[:commentable] ||= create(:article, user: options[:user]) unless options.key?(:commentable_id)
    end

    super
  end

  def lightweight_user_traits(traits)
    filtered = traits.reject { |trait| trait == :with_profile }
    filtered.unshift(:without_profile) if traits.exclude?(:with_profile) && traits.exclude?(:without_profile)
    filtered
  end

  def create_list(name, amount, *traits, **options)
    if %i[user article published_article comment].include?(name)
      return Array.new(amount) { create(name, *traits, **options) }
    end

    super
  end

  def insert_comments(count, user_id:, commentable_id: nil, commentable_ids: nil,
                      body_markdown: nil, processed_html: nil, created_at: Time.current, score: 0)
    now = Time.current
    offset = SecureRandom.hex(4)
    rows = Array.new(count) do |i|
      md = body_markdown ? "#{body_markdown} #{offset}-#{i}" : "Comment #{offset}-#{i}"
      {
        user_id: user_id,
        commentable_type: "Article",
        commentable_id: commentable_ids ? commentable_ids[i] : commentable_id,
        body_markdown: md,
        processed_html: processed_html || "<p>#{md}</p>",
        score: score,
        created_at: created_at,
        updated_at: now
      }
    end
    Comment.insert_all!(rows, returning: %i[id]).rows.flatten
  end

  def insert_articles(count, user_id:, published: true, published_at: Time.current,
                      title: nil, automod_label: "no_moderation_label", score: 0)
    now = Time.current
    offset = SecureRandom.hex(4)
    label_id = Article.automod_labels.fetch(automod_label.to_s)
    rows = Array.new(count) do |i|
      slug = "spam-spec-#{offset}-#{i}"
      { user_id: user_id, title: title || "Article #{slug}", slug: slug, path: "/u/#{slug}",
        body_markdown: "Body #{slug}", processed_html: "<p>Body #{slug}</p>", published: published,
        published_at: published_at, automod_label: label_id, score: score, created_at: now, updated_at: now }
    end
    Article.insert_all!(rows, returning: %i[id]).rows.flatten
  end

  def insert_mascot_user
    now = Time.current
    token = SecureRandom.hex(4)
    row = {
      username: "mascot_#{token}", name: "Mascot", email: "mascot_#{token}@example.com",
      confirmed_at: now, registered_at: now, created_at: now, updated_at: now
    }
    User.find(User.insert_all!([row], returning: %i[id]).rows.first.first)
  end

  def insert_vomit_reactions(reactable_type, reactable_ids)
    now = Time.current
    Reaction.insert_all!(Array(reactable_ids).map do |id|
      { user_id: mascot_user.id, reactable_id: id, reactable_type: reactable_type,
        category: "vomit", status: "valid", created_at: now, updated_at: now }
    end)
  end

  def with_rollback(*records)
    ActiveRecord::Base.transaction(requires_new: true) do
      yield
      raise ActiveRecord::Rollback
    end
  ensure
    records.each do |record|
      record.reload
      record.authorizer.clear_cache if record.respond_to?(:authorizer)
    end
  end

  before_all { RequestStore.clear! }

  let_it_be(:mascot_user) { insert_mascot_user }
  let_it_be(:shared_user, refind: true) { create(:user) }
  let_it_be(:other_user) { create(:user) }
  let_it_be(:profiled_user, refind: true) { create(:user, :with_profile) }
  let_it_be(:baseline_org) { create(:organization, baseline_score: 15) }
  let_it_be(:shared_article, refind: true) { create(:article, user: shared_user) }

  describe ".handle_article!" do
    subject(:handler) { described_class.handle_article!(article: article) }

    # Shared across examples; each example's savepoint rolls back the handler's writes, and
    # refind hands every example a fresh instance so per-example stubs and mutations don't leak.
    let(:article) { shared_article }
    let(:text_to_check) { [article.title, article.body_markdown].join("\n") }

    before do
      allow(Settings::General).to receive(:mascot_user_id) { mascot_user.id }
    end

    context "when content is not spam" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        # Mock content moderation labeling
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "no_moderation_label", compellingness_score: 0.5 })
      end

      it { is_expected.to eq(:not_spam) }
    end

    shared_examples "first-time spam offender" do
      before do
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
          .with(user: article.user, include_user_profile: false).and_return(false)
      end

      it "creates a reaction but does not suspend the user" do
        expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        expect(article.user.reload).not_to be_suspended
      end
    end

    shared_examples "multiple spam offender" do
      before do
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
          .with(user: article.user, include_user_profile: false).and_return(true)
      end

      it "creates a reaction, suspends the user, and creates a note for the user" do
        expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        expect(article.user.reload).to be_suspended
        expect(Note.where(noteable: article.user, reason: "automatic_suspend").count).to eq(1)
        expect(AuditLog.on_user(article.user).find_by(slug: "automatic_suspended").data)
          .to include("reason" => "too_many_spam_reactions")
      end
    end

    context "when spam is triggered by RateLimit" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: text_to_check).and_return(true)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        # Mock content moderation labeling
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "no_moderation_label", compellingness_score: 0.5 })
      end

      context "for a first-time offender" do
        it_behaves_like "first-time spam offender"
      end

      context "for a multiple offender" do
        it_behaves_like "multiple spam offender"

        it "creates a reaction, notes, suspends, and unpublishes all posts when applicable" do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: article.user, include_user_profile: false).and_return(true)
          allow(described_class).to receive(:unpublish_all_posts_when_user_auto_suspended?).and_return(true)
          expect(article).to be_published
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.user.reload).to be_suspended
          expect(article.reload).not_to be_published
          expect(Note.where(noteable: article.user, reason: "automatic_suspend").count).to eq(1)
        end
      end
    end

    context "when spam is triggered by AI check" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        article.user.update!(badge_achievements_count: 3)
        allow(article).to receive(:processed_html).and_return("<p>contains a <a href='spam.com'>link</a></p>")
        allow(Ai::ArticleCheck).to receive(:new).with(article).and_return(double(spam?: true))
        # Mock content moderation labeling
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "no_moderation_label", compellingness_score: 0.5 })
      end

      context "for a first-time offender" do
        it_behaves_like "first-time spam offender"
      end

      context "for a multiple offender" do
        it_behaves_like "multiple spam offender"
      end

      it "marks the author as spam once most of their recent posts are flagged" do
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?).and_return(false)
        insert_vomit_reactions("Article", insert_articles(2, user_id: article.user_id))

        handler
        expect(article.user.reload).to be_spam
      end
    end

    context "when the author publishes the same title for the third time in a day" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow(Ai::ContentModerationLabeler).to receive(:new).and_return(
          instance_double(Ai::ContentModerationLabeler,
                          evaluate: { label: "okay_and_on_topic", compellingness_score: 0.5 }),
        )
        allow(Ai::ArticleCheck).to receive(:new).and_return(instance_double(Ai::ArticleCheck, spam?: false))
      end

      # The model rejects a repeated title within five minutes, so farms space their copies out.
      def publish_copies(count, published_at: article.published_at - 1.hour)
        insert_articles(count, user_id: article.user_id, title: article.title, published_at: published_at)
      end

      it "flags it as clear spam without asking the labeler, even for a high-badge author" do
        article.user.update_column(:badge_achievements_count, 10)
        publish_copies(2)

        expect { expect(handler).to eq(:spam) }
          .to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
        expect(Ai::ContentModerationLabeler).not_to have_received(:new)
      end

      it "leaves a second copy alone" do
        publish_copies(1)

        expect(handler).to eq(:not_spam)
      end

      it "ignores copies published more than a day ago" do
        publish_copies(2, published_at: article.published_at - 2.days)

        expect(handler).to eq(:not_spam)
      end

      it "does not flag an earlier copy when it is checked again after later copies" do
        publish_copies(2, published_at: article.published_at + 1.hour)

        expect(handler).to eq(:not_spam)
      end
    end

    context "when Gemini blocks the article as PROHIBITED_CONTENT" do
      let(:blocked_response) do
        instance_double(HTTParty::Response,
                        success?: false, code: 403,
                        parsed_response: { "error" => {
                          "code" => 403, "message" => "Request blocked by content policy",
                          "metadata" => { "error_type" => "content_policy_violation",
                                          "provider_code" => "PROHIBITED_CONTENT",
                                          "raw" => { promptFeedback: { blockReason: "PROHIBITED_CONTENT" } }.to_json }
                        } })
      end

      before do
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow(Ai::Base).to receive(:post).and_return(blocked_response)
      end

      it "flags the article, labels it harmful, and marks the author as spam" do
        expect(handler).to eq(:spam)
        expect(Reaction.where(reactable: article, category: "vomit", user: mascot_user)).to exist
        expect(article.reload.automod_label).to eq("clear_and_obvious_harmful")
        expect(article.user.reload).to be_spam
        expect(AuditLog.on_user(article.user).find_by(slug: "automatic_spam").data)
          .to include("reason" => "prohibited_content", "reactable_type" => "Article", "reactable_id" => article.id)
      end
    end

    context "when an article without links goes through the escalation check" do
      let(:labeler) do
        instance_double(Ai::ContentModerationLabeler,
                        evaluate: { label: "no_moderation_label", compellingness_score: 0.5 })
      end

      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow(article).to receive(:processed_html).and_return("<p>DM me on Telegram @seller</p>")
        allow(Ai::ArticleCheck).to receive(:new).with(article)
          .and_return(instance_double(Ai::ArticleCheck, spam?: true))
        allow(Ai::ContentModerationLabeler).to receive(:new).and_return(labeler)
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?).and_return(false)
      end

      it "runs the spam check when the escalation check flags it" do
        allow(Ai::SpamEscalationCheck).to receive(:new)
          .and_return(instance_double(Ai::SpamEscalationCheck, escalate?: true))
        expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
      end

      it "skips the spam check when the escalation check doesn't flag it" do
        allow(Ai::SpamEscalationCheck).to receive(:new)
          .and_return(instance_double(Ai::SpamEscalationCheck, escalate?: false))
        expect(handler).to eq(:not_spam)
        expect(Ai::ArticleCheck).not_to have_received(:new)
      end

      it "skips the spam check while :spam_escalation is off, even with an OpenRouter key" do
        stub_const("Ai::Base::DEFAULT_KEY", "test-openrouter-key")
        allow(Ai::TypeSafe::Client).to receive(:new)

        expect(handler).to eq(:not_spam)
        expect(Ai::TypeSafe::Client).not_to have_received(:new)
        expect(Ai::ArticleCheck).not_to have_received(:new)
      end

      it "escalates to the spam check when Jev flags off-platform contact" do
        enable_jev_for(:spam_escalation)
        requests = stub_jev(offplatform_contact: 0.9)

        expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        expect(requests.first[:state][:content]).to eq(text_to_check)
      end
    end

    context "when escalation and the article spam check both run on Jev without a Gemini key" do
      before do
        stub_const("Ai::Base::DEFAULT_KEY", nil)
        enable_jev_for(:spam_escalation, :article_spam_check)
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(article).to receive(:processed_html).and_return("<p>DM me on Telegram @seller</p>")
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?).and_return(false)
      end

      it "flags the article when both checks agree" do
        requests = stub_jev(offplatform_contact: 0.9, malicious: 0.95)

        expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        expect(requests.size).to eq(2)
      end

      it "does not flag the article when the spam check disagrees" do
        requests = stub_jev(offplatform_contact: 0.9, good_faith: 0.9)

        expect(handler).to eq(:not_spam)
        expect(requests.size).to eq(2)
      end
    end

    context "when spam is triggered by linked domain net_score check" do
      let_it_be(:linked_domain, refind: true) { LinkedDomain.create!(host: "bad-seo-site.com", net_score: -2000) }
      let(:spam_domain) { "bad-seo-site.com" }

      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(article).to receive(:processed_html).and_return("<a href=\"https://#{spam_domain}/foo\">spam link</a>")
        article_check = instance_double(Ai::ArticleCheck, spam?: false)
        allow(Ai::ArticleCheck).to receive(:new).with(article).and_return(article_check)
        # Mock content moderation labeling
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "no_moderation_label", compellingness_score: 0.5 })
      end

      context "when user score is 0" do
        before { article.user.update!(score: 0) }

        it "triggers spam reaction and labels as clear_and_obvious_spam when domain net_score is <= -2000" do
          linked_domain.update!(net_score: -2000)
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
        end

        it "returns :not_spam when domain net_score is > -2000" do
          linked_domain.update!(net_score: -1999)
          expect(handler).to eq(:not_spam)
        end

        it "triggers spam reaction and labels as clear_and_obvious_spam when html uses single quotes" do
          allow(article).to receive(:processed_html).and_return("<a href='https://#{spam_domain}/foo'>spam link</a>")
          linked_domain.update!(net_score: -2000)
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
        end
      end

      context "when the admin threshold is customized" do
        before do
          allow(Settings::RateLimit).to receive(:linked_domain_spam_score_threshold).and_return(500)
          article.user.update!(score: 0)
        end

        it "flags posts linking to domains at the custom threshold" do
          linked_domain.update!(net_score: -500)
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        end

        it "does not flag posts linking to domains above the custom threshold" do
          linked_domain.update!(net_score: -499)
          expect(handler).to eq(:not_spam)
        end
      end

      context "when user score is 50" do
        before { article.user.update!(score: 50) }

        it "triggers spam reaction and labels as clear_and_obvious_spam when domain net_score is <= -12000" do
          linked_domain.update!(net_score: -12000)
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
        end

        it "returns :not_spam when domain net_score is > -12000" do
          linked_domain.update!(net_score: -11999)
          expect(handler).to eq(:not_spam)
        end
      end

      context "when user score is greater than 50" do
        before { article.user.update!(score: 51) }

        it "skips the check and returns :not_spam even if domain net_score is very low" do
          linked_domain.update!(net_score: -100000)
          expect(handler).to eq(:not_spam)
        end
      end

      context "when user is not a low-trust user or has proven prior content" do
        before do
          article.user.update!(score: 0)
          linked_domain.update!(net_score: -100_000)
        end

        it "skips the check when user has 4 or more badges" do
          article.user.update_column(:badge_achievements_count, 4)
          expect(handler).to eq(:not_spam)
        end

        it "skips the check when user is trusted" do
          article.user.add_role(:trusted)
          expect(handler).to eq(:not_spam)
        end

        it "skips the check when user has a prior high-quality published article" do
          insert_articles(1, user_id: article.user_id, automod_label: "very_good_and_on_topic")
          expect(handler).to eq(:not_spam)
        end

        it "skips the check when user has a prior published article meeting index_minimum_score" do
          insert_articles(1, user_id: article.user_id, score: Settings::UserExperience.index_minimum_score)
          expect(handler).to eq(:not_spam)
        end

        it "skips the check when user has at least 2 prior okay_and_on_topic articles with positive score" do
          insert_articles(2, user_id: article.user_id, automod_label: "okay_and_on_topic", score: 5)
          expect(handler).to eq(:not_spam)
        end

        it "uses badge_achievements_count * 10 as minimum effective author score when user.score is 0" do
          article.user.update_column(:badge_achievements_count, 2)
          linked_domain.update!(net_score: -5999)
          expect(described_class.handle_article!(article: article)).to eq(:not_spam)

          linked_domain.update!(net_score: -6000)
          expect do
            described_class.handle_article!(article: article)
          end.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
        end
      end

      context "when user score is 20" do
        before { article.user.update!(score: 20) }

        it "triggers spam reaction and labels as clear_and_obvious_spam when domain net_score is <= -6000" do
          linked_domain.update!(net_score: -6000)
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
        end

        it "returns :not_spam when domain net_score is > -6000" do
          linked_domain.update!(net_score: -5999)
          expect(handler).to eq(:not_spam)
        end
      end

      context "with invalid URLs in HTML" do
        before do
          article.user.update!(score: 0)
          allow(article).to receive(:processed_html).and_return("<a href=\"http://[\">bad link</a>")
        end

        it "gracefully handles URI parse errors and returns :not_spam" do
          expect(handler).to eq(:not_spam)
        end
      end

      context "for a first-time offender" do
        before do
          article.user.update!(score: 0)
          linked_domain.update!(net_score: -2000)
        end

        it_behaves_like "first-time spam offender"
      end

      context "for a multiple offender" do
        before do
          article.user.update!(score: 0)
          linked_domain.update!(net_score: -2000)
        end

        it_behaves_like "multiple spam offender"
      end
    end

    context "when content moderation labeler identifies spam" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "clear_and_obvious_spam", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("clear_and_obvious_spam")
        allow(article).to receive(:update_column)
      end

      context "for a first-time offender" do
        before do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: article.user, include_user_profile: false).and_return(false)
        end

        it "creates a reaction, does not suspend the user, and returns :spam", :aggregate_failures do
          expect { expect(handler).to eq(:spam) }
            .to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.user.reload).not_to be_suspended
        end
      end

      context "for a multiple offender" do
        before do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: article.user, include_user_profile: false).and_return(true)
        end

        it "creates a reaction, suspends the user, and returns :spam" do
          expect { handler }.to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.user.reload).to be_suspended
          expect(handler).to eq(:spam)
        end
      end

      # Two earlier flags plus the mascot's vomit on the current article make three, which is enough
      # to mark the author. Each sparing case breaks exactly one condition.
      context "with a low-trust author whose earlier posts were already auto-flagged" do
        let(:author) { article.user }
        let(:earlier_ids) { insert_articles(2, user_id: author.id, automod_label: "clear_and_obvious_spam") }
        let(:earlier_flags) do
          Reaction.where(user_id: mascot_user.id, reactable_type: "Article", reactable_id: earlier_ids)
        end
        let(:auto_spam_notes) { Note.where(noteable: author, reason: "automatic_spam") }

        before do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: author, include_user_profile: false).and_return(false)
          now = Time.current
          Reaction.insert_all!(earlier_ids.map do |id|
            { user_id: mascot_user.id, reactable_id: id, reactable_type: "Article",
              category: "vomit", status: "valid", created_at: now, updated_at: now }
          end)
        end

        it "marks the author as spam, logs an audit entry, leaves a single note, and avoids duplicates",
           :aggregate_failures do
          expect { described_class.handle_article!(article: article) }.to change(auto_spam_notes, :count).by(1)

          expect(author.reload).to be_spam
          expect(author).not_to be_suspended
          expect(AuditLog.on_user(author).find_by(slug: "automatic_spam").data)
            .to include("reason" => "repeat_auto_flagged_articles", "flagged_article_count" => 3)

          note = auto_spam_notes.last
          expect(note.author_id).to eq(mascot_user.id)
          expect(note.content).to eq(
            I18n.t("services.spam.article_handler.marked_spam_repeat_auto_flags", count: 3),
          )
          expect(Note.where(noteable: author, reason: "automatic_suspend")).to be_empty

          expect { described_class.handle_article!(article: article) }.not_to change(auto_spam_notes, :count)
          later_article = Article.find(insert_articles(1, user_id: author.id).first)
          described_class.handle_article!(article: later_article)
          expect(later_article.reload.automod_label).to eq("clear_and_obvious_spam")
          expect(auto_spam_notes.count).to eq(1)
        end

        it "suspends instead when the author already has too many confirmed flags", :aggregate_failures do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: author, include_user_profile: false).and_return(true)
          handler
          expect(author.reload).to be_suspended
          expect(author).not_to be_spam
          expect(auto_spam_notes).to be_empty
        end

        it "marks authors with 3 badges, confirmed flags, harmful/inciting labels, and likely_spam flags",
           :aggregate_failures do
          insert_vomit_reactions("Article", article.id)
          labels = Article.automod_labels
          check_marked = lambda do |&block|
            with_rollback(author, article) do
              block.call
              expect(described_class.__send__(:repeat_auto_flagged_author?, user: author)).to be(true)
            end
          end

          check_marked.call { author.update_column(:badge_achievements_count, 3) }
          check_marked.call { earlier_flags.update_all(status: "confirmed") }
          check_marked.call do
            Article.where(id: earlier_ids.first).update_all(automod_label: labels["clear_and_obvious_harmful"])
            Article.where(id: earlier_ids.second).update_all(automod_label: labels["clear_and_obvious_inciting"])
          end
          check_marked.call { Article.where(id: earlier_ids.first).update_all(automod_label: labels["likely_spam"]) }
        end

        it "spares authors when badge, share, status, recency, label, quality, or ownership rules fail",
           :aggregate_failures do
          insert_vomit_reactions("Article", article.id)
          expect(described_class.__send__(:repeat_auto_flagged_author?, user: author)).to be(true)
          first_earlier = Article.where(id: earlier_ids.first)
          other_user_id = other_user.id
          check_spared = lambda do |&block|
            with_rollback(author, article) do
              block.call
              expect(described_class.__send__(:repeat_auto_flagged_author?, user: author)).to be(false)
            end
          end

          check_spared.call { insert_articles(2, user_id: author.id) }
          check_spared.call { author.update_column(:badge_achievements_count, 4) }
          check_spared.call { earlier_flags.update_all(status: "invalid") }
          check_spared.call { earlier_flags.first.destroy }
          check_spared.call { first_earlier.update_all(published_at: 2.months.ago) }
          check_spared.call { first_earlier.update_all(published: false) }
          check_spared.call { first_earlier.update_all(automod_label: Article.automod_labels["okay_and_on_topic"]) }
          check_spared.call { insert_articles(1, user_id: author.id, automod_label: "very_good_and_on_topic") }
          check_spared.call { earlier_flags.first.update_column(:user_id, other_user_id) }
          check_spared.call { first_earlier.update_all(user_id: other_user_id) }
        end
      end

      context "when the mascot's reaction isn't created" do
        before do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?).and_return(false)
          allow(Rails.logger).to receive(:warn)
        end

        it "logs a warning when the reaction fails validation" do
          allow(article).to receive(:published).and_return(false)
          handler
          expect(Rails.logger).to have_received(:warn).with(/Spam reaction not created for Article #{article.id}/)
        end

        it "stays quiet when the mascot has already reacted" do
          create(:reaction, user: mascot_user, reactable: article, category: "vomit")
          handler
          expect(Rails.logger).not_to have_received(:warn).with(/Spam reaction not created/)
        end
      end
    end

    context "when content moderation labeler identifies clear and obvious harmful content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "clear_and_obvious_harmful", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("clear_and_obvious_harmful")
        allow(article).to receive(:update_column)
      end

      context "for a first-time offender" do
        before do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: article.user, include_user_profile: false).and_return(false)
        end

        it "creates a reaction, does not suspend the user, and returns :spam", :aggregate_failures do
          expect { expect(handler).to eq(:spam) }
            .to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.user.reload).not_to be_suspended
        end
      end
    end

    context "when content moderation labeler identifies likely harmful content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "likely_harmful", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("likely_harmful")
        allow(article).to receive(:update_column)
      end

      it "bypasses badge count restrictions but still runs checks" do
        article.user.update!(badge_achievements_count: 10) # High badge count
        allow(Ai::ArticleCheck).to receive(:new).with(article).and_return(double(spam?: false))
        
        expect(handler).to eq(:not_spam)
      end
    end

    context "when content moderation labeler identifies clear and obvious inciting content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "clear_and_obvious_inciting", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("clear_and_obvious_inciting")
        allow(article).to receive(:update_column)
      end

      context "for a first-time offender" do
        before do
          allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?)
            .with(user: article.user, include_user_profile: false).and_return(false)
        end

        it "creates a reaction, does not suspend the user, and returns :spam", :aggregate_failures do
          expect { expect(handler).to eq(:spam) }
            .to change { Reaction.where(reactable: article, category: "vomit").count }.by(1)
          expect(article.user.reload).not_to be_suspended
        end
      end
    end

    context "when content moderation labeler identifies likely inciting content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "likely_inciting", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("likely_inciting")
        allow(article).to receive(:update_column)
      end

      it "bypasses badge count restrictions but still runs checks" do
        article.user.update!(badge_achievements_count: 10) # High badge count
        allow(Ai::ArticleCheck).to receive(:new).with(article).and_return(double(spam?: false))
        
        expect(handler).to eq(:not_spam)
      end
    end

    context "when content moderation labeler identifies likely spam" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(false)
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "likely_spam", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("likely_spam")
        allow(article).to receive(:update_column)
      end

      it "bypasses badge count restrictions but still runs checks" do
        article.user.update!(badge_achievements_count: 10) # High badge count
        allow(Ai::ArticleCheck).to receive(:new).with(article).and_return(double(spam?: false))
        
        expect(handler).to eq(:not_spam)
      end
    end

    context "when content moderation labeler identifies high quality content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(true) # Would normally trigger spam
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(true) # Would normally trigger spam
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "very_good_and_on_topic", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("very_good_and_on_topic")
        allow(article).to receive(:update_column)
      end

      it "bypasses all spam checks" do
        expect(handler).to eq(:not_spam)
      end
    end

    context "when content moderation labeler identifies great content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(true) # Would normally trigger spam
        allow(Ai::ArticleCheck).to receive_message_chain(:new, :spam?).and_return(true) # Would normally trigger spam
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "great_and_on_topic", compellingness_score: 0.5 })
        allow(article).to receive(:automod_label).and_return("great_and_on_topic")
        allow(article).to receive(:update_column)
      end

      it "bypasses all spam checks" do
        expect(handler).to eq(:not_spam)
      end
    end

    context "when the article comes from an account with minimum indexing set" do
      let_it_be(:article, refind: true) { create(:article, user: shared_user, organization: baseline_org) }
      let(:organization) { baseline_org }

      before do
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(true)
        allow(Ai::ArticleCheck).to receive(:new)
      end

      it "never marks the article as spam and enforces a minimum label of okay_and_on_topic" do
        labeler = instance_double(
          Ai::ContentModerationLabeler,
          evaluate: { label: "clear_and_obvious_spam", compellingness_score: 0.3 },
        )
        allow(Ai::ContentModerationLabeler).to receive(:new).with(article).and_return(labeler)

        expect { expect(handler).to eq(:not_spam) }
          .not_to(change { Reaction.where(reactable: article, category: "vomit").count })
        expect(article.reload.automod_label).to eq("okay_and_on_topic")
        expect(article.compellingness_score).to eq(0.3)
        expect(article.user.reload).not_to be_spam
        expect(article.user).not_to be_suspended
        expect(Ai::ArticleCheck).not_to have_received(:new)
      end

      it "preserves positive recognition when the labeler assigns a higher quality label" do
        labeler = instance_double(
          Ai::ContentModerationLabeler,
          evaluate: { label: "very_good_and_on_topic", compellingness_score: 0.85 },
        )
        allow(Ai::ContentModerationLabeler).to receive(:new).with(article).and_return(labeler)

        expect(handler).to eq(:not_spam)
        expect(article.reload.automod_label).to eq("very_good_and_on_topic")
        expect(article.compellingness_score).to eq(0.85)
      end

      it "skips linked-domain and repeated-title spam overrides" do
        LinkedDomain.create!(host: "bad-seo-site.com", net_score: -50_000)
        allow(article).to receive(:processed_html).and_return('<a href="https://bad-seo-site.com/foo">link</a>')
        insert_articles(2, user_id: article.user_id, title: article.title, published_at: article.published_at - 1.hour)
        labeler = instance_double(
          Ai::ContentModerationLabeler,
          evaluate: { label: "likely_spam", compellingness_score: 0.4 },
        )
        allow(Ai::ContentModerationLabeler).to receive(:new).with(article).and_return(labeler)

        expect(handler).to eq(:not_spam)
        expect(article.reload.automod_label).to eq("okay_and_on_topic")
      end

      it "assigns okay_and_on_topic when content moderation is unavailable" do
        stub_const("Ai::Base::DEFAULT_KEY", nil)

        expect(handler).to eq(:not_spam)
        expect(article.reload.automod_label).to eq("okay_and_on_topic")
      end

      it "applies the same protection when the author is a member of a minimum-indexed organization" do
        personal_article = shared_article
        create(:organization_membership, user: personal_article.user, organization: organization,
                                         type_of_user: "member")
        labeler = instance_double(
          Ai::ContentModerationLabeler,
          evaluate: { label: "clear_and_obvious_spam", compellingness_score: 0.5 },
        )
        allow(Ai::ContentModerationLabeler).to receive(:new).with(personal_article).and_return(labeler)

        expect(described_class.handle_article!(article: personal_article)).to eq(:not_spam)
        expect(personal_article.reload.automod_label).to eq("okay_and_on_topic")
      end
    end

    context "when a low-trust account posts a platform-impersonation phishing or signup lure" do
      let_it_be(:phishing_author, refind: true) do
        create(:user, name: "𝘿𝙚𝙫 𝙎𝙪𝙥𝙥𝙤𝙧𝙩 𝙏𝙚𝙖𝙢", username: "devteamsupp", badge_achievements_count: 0)
      end
      let_it_be(:article, refind: true) do
        create(
          :published_article,
          user: phishing_author,
          title: "Mаndаtоry usеr vеrificаtiоn",
          body_markdown: "𝙈𝙖𝙣𝙙𝙖𝙩𝙤𝙧𝙮 𝙪𝙨𝙚𝙧 𝙫𝙚𝙧𝙞𝙛𝙞𝙘𝙖𝙩𝙞𝙤𝙣\n" \
                         "Dеar User, we require vеriflcation of your account. Please log in via:\ntr.ee/dev-to",
        )
      end
      let(:labeler_double) do
        instance_double(Ai::ContentModerationLabeler,
                        evaluate: { label: "no_moderation_label", compellingness_score: 0.2 })
      end

      before do
        stub_const("Ai::Base::DEFAULT_KEY", "present")
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::ContentModerationLabeler).to receive(:new).and_return(labeler_double)
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_article_reactions?).and_return(false)
      end

      it "flags the article and immediately marks the low-trust author as spam on their first post" do
        phishing_checker = instance_double(Ai::PhishingSignupCheck, spam?: true)
        allow(Ai::PhishingSignupCheck).to receive(:new).with(article).and_return(phishing_checker)

        expect(handler).to eq(:spam)
        expect(Reaction.where(reactable: article, category: "vomit", user: mascot_user)).to exist
        expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
        expect(phishing_author.reload).to be_spam
        expect(AuditLog.on_user(phishing_author).find_by(slug: "automatic_spam").data)
          .to include("reason" => "low_trust_phishing_or_signup", "reactable_type" => "Article")
      end

      it "works with Jev enabled for :phishing_signup_check without a Gemini key" do
        stub_const("Ai::Base::DEFAULT_KEY", nil)
        enable_jev_for(:phishing_signup_check)
        stub_jev(platform_impersonation: 0.95, phishing_or_verification_lure: 0.95)

        expect(handler).to eq(:spam)
        expect(phishing_author.reload).to be_spam
      end

      it "skips the check for established or trusted users (4+ badges)" do
        phishing_author.update_column(:badge_achievements_count, 4)
        allow(Ai::PhishingSignupCheck).to receive(:new)
        allow(Ai::ArticleCheck).to receive(:new)

        expect(handler).to eq(:not_spam)
        expect(Ai::PhishingSignupCheck).not_to have_received(:new)
        expect(phishing_author.reload).not_to be_spam
      end
    end
  end

  describe ".handle_comment!" do
    subject(:handler) { described_class.handle_comment!(comment: comment) }

    let_it_be(:comment, refind: true) { create(:comment, user: shared_user, commentable: shared_article) }

    before do
      allow(Settings::General).to receive(:mascot_user_id) { mascot_user.id }
      stub_const("Ai::Base::DEFAULT_KEY", "present")
    end

    shared_examples "comment first-time spam offender" do
      before do
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_comment_reactions?)
          .with(user: comment.user, include_user_profile: false).and_return(false)
      end

      it "creates a reaction but does not suspend the user" do
        expect { handler }.to change { Reaction.where(reactable: comment, category: "vomit").count }.by(1)
        expect(comment.user.reload).not_to be_suspended
      end
    end

    shared_examples "comment multiple spam offender" do
      before do
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_comment_reactions?)
          .with(user: comment.user, include_user_profile: false).and_return(true)
      end

      it "creates a reaction, suspends the user, and creates a note" do
        expect { handler }.to change { Reaction.where(reactable: comment, category: "vomit").count }.by(1)
        expect(comment.user.reload).to be_suspended
        expect(Note.where(noteable: comment.user, reason: "automatic_suspend").count).to eq(1)
      end
    end

    context "when user is trusted" do
      it "returns :not_spam if user has > 6 badges" do
        comment.user.update!(badge_achievements_count: 7)
        expect(handler).to eq(:not_spam)
      end

      it "returns :not_spam if user is a base subscriber" do
        comment.user.add_role(:base_subscriber)
        expect(handler).to eq(:not_spam)
      end
    end

    context "when domain-based spam is triggered" do
      let_it_be(:spam_domain) { "spam-site-dot-com" }
      let_it_be(:comment, refind: true) do
        create(:comment, user: shared_user, commentable: shared_article,
                         body_markdown: "Spammy: <a href=\"https://#{spam_domain}\">spam</a>")
      end

      before_all do
        html = "<p>I love <a href=\"https://#{spam_domain}\">this site</a></p>"
        insert_comments(9, user_id: comment.user_id, commentable_id: comment.commentable_id,
                           processed_html: html, created_at: 24.hours.ago, score: -101)
        insert_comments(2, user_id: comment.user_id, commentable_id: comment.commentable_id,
                           processed_html: html, created_at: 24.hours.ago, score: 0)
      end

      it "returns :spam without triggering RateLimit or AI checks", :aggregate_failures do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?)
        allow(Ai::CommentCheck).to receive(:new)

        expect(handler).to eq(:spam)
        expect(Settings::RateLimit).not_to have_received(:trigger_spam_for?)
        expect(Ai::CommentCheck).not_to have_received(:new)
      end

      context "for a first-time offender" do
        it_behaves_like "comment first-time spam offender"
      end

      context "for a multiple offender" do
        it_behaves_like "comment multiple spam offender"
      end
    end

    # NEW: Tests to ensure adjacent, non-spammy behavior is ignored.
    context "when domain-based check has no false positives" do
      let_it_be(:spam_domain) { "not-really-spam-dot-com" }
      let_it_be(:comment, refind: true) do
        create(:comment, user: shared_user, commentable: shared_article,
                         body_markdown: "Check this: <a href=\"https://#{spam_domain}\">link</a>")
      end
      let(:domain_html) { "<p><a href=\"https://#{spam_domain}\">link</a></p>" }

      before do
        # Ensure other spam checks are off
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(Ai::CommentCheck).to receive_message_chain(:new, :spam?).and_return(false)
      end

      it "does not trigger spam if there are exactly 10 other comments", :aggregate_failures do
        # Make all 10 low-scoring (100%), but the count is not > 10
        insert_comments(10, user_id: comment.user_id, commentable_id: comment.commentable_id,
                            processed_html: domain_html, created_at: 24.hours.ago, score: -101)

        expect { expect(handler).to eq(:not_spam) }.not_to change(Reaction, :count)
      end

      it "does not trigger spam if 80% or fewer comments are low-scoring" do
        # Make 12 of 15 (exactly 80%) low-scoring. The threshold is > 80%.
        insert_comments(12, user_id: comment.user_id, commentable_id: comment.commentable_id,
                            processed_html: domain_html, created_at: 24.hours.ago, score: -101)
        insert_comments(3, user_id: comment.user_id, commentable_id: comment.commentable_id,
                           processed_html: domain_html, created_at: 24.hours.ago, score: 0)

        expect(handler).to eq(:not_spam)
      end

      it "does not trigger spam if comments are older than 48 hours" do
        # These comments are outside the 48-hour window
        insert_comments(11, user_id: comment.user_id, commentable_id: comment.commentable_id,
                            processed_html: domain_html, created_at: 50.hours.ago, score: -101)

        expect(handler).to eq(:not_spam)
      end

      it "ignores domains outside links and handles malformed mailto links without raising", :aggregate_failures do
        comment.update!(body_markdown: "I heard that #{spam_domain} is a cool site.")
        expect(described_class.handle_comment!(comment: comment)).to eq(:not_spam)

        comment.update!(body_markdown: "[email](mailto:user@)")
        expect(described_class.handle_comment!(comment: comment)).to eq(:not_spam)
      end
    end

    context "when spam is triggered by RateLimit" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: comment.body_markdown).and_return(true)
      end

      it "does not perform the AI check" do
        expect(Ai::CommentCheck).not_to receive(:new)
        handler
      end

      context "for a first-time offender" do
        it_behaves_like "comment first-time spam offender"
      end

      context "for a multiple offender" do
        it_behaves_like "comment multiple spam offender"
      end
    end

    context "when spam is triggered by AI check" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(comment).to receive(:processed_html).and_return("<a href=\"spam.com\">spam</a>")
        allow(Ai::CommentCheck).to receive_message_chain(:new, :spam?).and_return(true)
      end

      context "for a first-time offender" do
        it_behaves_like "comment first-time spam offender"
      end

      context "for a multiple offender" do
        it_behaves_like "comment multiple spam offender"
      end
    end

    context "when Gemini blocks the comment as PROHIBITED_CONTENT" do
      let(:blocked_response) do
        instance_double(HTTParty::Response,
                        success?: false, code: 403,
                        parsed_response: { "error" => {
                          "code" => 403, "message" => "Request blocked by content policy",
                          "metadata" => { "error_type" => "content_policy_violation",
                                          "provider_code" => "PROHIBITED_CONTENT",
                                          "raw" => { promptFeedback: { blockReason: "PROHIBITED_CONTENT" } }.to_json }
                        } })
      end

      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(comment).to receive(:processed_html).and_return("<a href=\"spam.com\">spam</a>")
        allow(Ai::Base).to receive(:post).and_return(blocked_response)
      end

      it "flags the comment and marks the author as spam" do
        expect(handler).to eq(:spam)
        expect(Reaction.where(reactable: comment, category: "vomit", user: mascot_user)).to exist
        expect(comment.user.reload).to be_spam
      end

      it "leaves the comment alone when only the surrounding context was blocked" do
        answer = { "choices" => [{ "message" => { "content" => "NO" } }] }
        allowed_response = instance_double(HTTParty::Response, success?: true, code: 200, parsed_response: answer)
        allow(Ai::Base).to receive(:post).and_return(blocked_response, allowed_response)
        expect(handler).to eq(:not_spam)
        expect(comment.user.reload).not_to be_spam
      end
    end

    context "when the comment already sent notifications" do
      let_it_be(:recipient) { other_user }
      let_it_be(:other_comment) { create(:comment, user: comment.user, commentable: comment.commentable) }
      let_it_be(:mention, refind: true) { create(:mention, mentionable: comment, user: recipient) }

      before_all do
        create(:notification, user: recipient, organization: nil, notifiable: comment)
        create(:notification, user: recipient, organization: nil, notifiable: mention)
        create(:notification, user: recipient, organization: nil, notifiable: other_comment)
      end

      it "removes the comment and mention notifications once the comment is flagged as spam" do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: comment.body_markdown).and_return(true)

        handler

        expect(Notification.where(notifiable: comment)).not_to exist
        expect(Notification.where(notifiable: mention)).not_to exist
        expect(Notification.where(notifiable: other_comment)).to exist
      end

      it "keeps the notifications when the comment is not spam" do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)

        expect(handler).to eq(:not_spam)
        expect(Notification.where(notifiable: comment)).to exist
        expect(Notification.where(notifiable: mention)).to exist
      end

      it "removes notifications on a duplicate check when the mascot's flag is still valid or confirmed" do
        create(:reaction, user: mascot_user, reactable: comment, category: "vomit", status: "valid")
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: comment.body_markdown).and_return(true)

        handler

        expect(Notification.where(notifiable: comment)).not_to exist
        expect(Notification.where(notifiable: mention)).not_to exist
      end

      it "keeps the notifications when an existing mascot flag was marked invalid by an admin" do
        create(:reaction, user: mascot_user, reactable: comment, category: "vomit", status: "invalid")
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: comment.body_markdown).and_return(true)

        handler

        expect(Notification.where(notifiable: comment)).to exist
        expect(Notification.where(notifiable: mention)).to exist
      end

      it "does not recreate a mention notification when MentionWorker runs before score recalculation" do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: comment.body_markdown).and_return(true)

        handler
        expect(comment.reload.score).to be >= 0

        Notifications::NewMention::Send.call(mention.reload)

        expect(Notification.where(notifiable: mention)).not_to exist
      end
    end

    context "when a comment without links is flagged by the escalation check" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
        allow(comment).to receive(:processed_html).and_return("<p>WhatsApp +1 555 0100 for verified accounts</p>")
        allow(Ai::SpamEscalationCheck).to receive(:new)
          .and_return(instance_double(Ai::SpamEscalationCheck, escalate?: true))
        allow(Ai::CommentCheck).to receive(:new).with(comment)
          .and_return(instance_double(Ai::CommentCheck, spam?: true))
      end

      it_behaves_like "comment first-time spam offender"
    end

    # Two earlier flags plus the mascot's vomit on the current comment make three.
    context "with a low-trust commenter whose earlier comments were already auto-flagged" do
      let(:commenter) { comment.user }
      let(:auto_spam_notes) { Note.where(noteable: commenter, reason: "automatic_spam") }

      before do
        allow(comment).to receive(:processed_html).and_return("<a href=\"spam.com\">spam</a>")
        allow(Ai::CommentCheck).to receive(:new).with(comment)
          .and_return(instance_double(Ai::CommentCheck, spam?: true))
        now = Time.current
        earlier_ids = insert_comments(2, user_id: commenter.id, commentable_id: comment.commentable_id)
        Reaction.insert_all!(earlier_ids.map do |id|
          { user_id: mascot_user.id, reactable_id: id, reactable_type: "Comment",
            category: "vomit", status: "valid", created_at: now, updated_at: now }
        end)
      end

      it "marks the commenter as spam without waiting for moderator confirmation" do
        handler
        expect(commenter.reload).to be_spam
        expect(commenter).not_to be_suspended
        expect(AuditLog.on_user(commenter).find_by(slug: "automatic_spam").data)
          .to include("reason" => "repeat_auto_flagged_comments", "flagged_comment_count" => 3)
        expect(auto_spam_notes.last.content)
          .to eq(I18n.t("services.spam.comment_handler.marked_spam_repeat_auto_flags", count: 3))
      end

      it "applies count, status, badge, share, and 10-flag volume thresholds for repeat auto-flagged commenters",
         :aggregate_failures do
        insert_vomit_reactions("Comment", comment.id)
        expect(described_class.__send__(:repeat_auto_flagged_commenter?, user: commenter)).to be(true)

        check_repeat = lambda do |expected, &block|
          with_rollback(commenter) do
            block.call
            expect(described_class.__send__(:repeat_auto_flagged_commenter?, user: commenter)).to be(expected)
          end
        end

        check_repeat.call(false) { Reaction.where(user_id: mascot_user.id).first.destroy }
        check_repeat.call(false) { Reaction.where(user_id: mascot_user.id).first.update_column(:status, "invalid") }
        check_repeat.call(false) { commenter.update_column(:badge_achievements_count, 4) }
        check_repeat.call(false) { insert_comments(4, user_id: commenter.id, commentable_id: comment.commentable_id) }
        check_repeat.call(true) do
          insert_vomit_reactions("Comment", insert_comments(7, user_id: commenter.id,
                                                               commentable_id: comment.commentable_id))
          insert_comments(11, user_id: commenter.id, commentable_id: comment.commentable_id) # 10 flags on 21 comments
        end
      end
    end

    context "when a new account comments on more than 20 posts in a day" do
      let_it_be(:commenter, refind: true) { create(:user, registered_at: 1.day.ago) }
      let_it_be(:comment, refind: true) { create(:comment, user: commenter, commentable: shared_article) }

      before do
        insert_comments(20, user_id: commenter.id, commentable_ids: (1..20).map { |i| comment.commentable_id + i })
        allow(Ai::CommentCheck).to receive(:new)
      end

      it "marks the account as spam without running the content checks" do
        allow(Notifications::RemoveBySpammerWorker).to receive(:perform_async)

        expect(handler).to eq(:spam)
        expect(commenter.reload).to be_spam
        expect(Notifications::RemoveBySpammerWorker).to have_received(:perform_async).with(commenter.id)
        expect(AuditLog.on_user(commenter).find_by(slug: "automatic_spam").data)
          .to include("reason" => "new_account_comment_flood", "commented_post_count" => 21)
        expect(Ai::CommentCheck).not_to have_received(:new)
      end

      it "spares older, trusted, admin, single-post-repeat, and minimum-indexed org accounts", :aggregate_failures do
        expect(described_class.__send__(:new_account_comment_flood_count, user: commenter)).to eq(21)

        check_spared = lambda do |&block|
          with_rollback(commenter) do
            block.call
            expect(described_class.__send__(:new_account_comment_flood_count, user: commenter)).to be_nil
          end
        end

        check_spared.call { commenter.update_column(:registered_at, 4.days.ago) }
        check_spared.call { commenter.add_role(:admin) }
        check_spared.call { commenter.add_role(:trusted) }
        check_spared.call do
          Comment.where(user: commenter).where.not(id: comment.id).first
            .update_columns(commentable_id: comment.commentable_id, commentable_type: comment.commentable_type)
        end
        check_spared.call do
          create(:organization_membership, user: commenter, organization: baseline_org, type_of_user: "member")
        end
        expect(described_class.__send__(:new_account_comment_flood_count, user: commenter)).to eq(21)
      end
    end

    context "when the commenter belongs to an organization with baseline_score > 0" do
      let(:organization) { baseline_org }

      before do
        create(:organization_membership, user: comment.user, organization: organization, type_of_user: "member")
      end

      it "creates a spam reaction on the comment but never auto-suspends or marks the user as spam" do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).with(text: comment.body_markdown).and_return(true)
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_comment_reactions?)
          .with(user: comment.user, include_user_profile: false).and_return(true)

        expect { handler }.to change { Reaction.where(reactable: comment, category: "vomit").count }.by(1)
        expect(comment.user.reload).not_to be_suspended
        expect(comment.user).not_to be_spam
      end
    end

    context "when a low-trust puppet account impersonating support comments @-mentions" do
      let_it_be(:puppet_user, refind: true) do
        create(:user, name: "𝘿𝙚𝙫 𝙎𝙪𝙥𝙥𝙤𝙧𝙩 𝙏𝙚𝙖𝙢", username: "ladiaoksaowo", badge_achievements_count: 0)
      end
      let_it_be(:mentioned_user) { other_user }
      let_it_be(:comment, refind: true) do
        create(:comment, user: puppet_user, commentable: shared_article,
                         body_markdown: "Hello @#{mentioned_user.username}")
      end

      it "flags the comment, removes mention notifications, and immediately marks the puppet account as spam" do
        phishing_checker = instance_double(Ai::PhishingSignupCheck, spam?: true)
        allow(Ai::PhishingSignupCheck).to receive(:new).with(comment).and_return(phishing_checker)
        allow(Notifications::RemoveBySpammerWorker).to receive(:perform_async)

        expect(handler).to eq(:spam)
        expect(Reaction.where(reactable: comment, category: "vomit", user: mascot_user)).to exist
        expect(puppet_user.reload).to be_spam
        expect(Notifications::RemoveBySpammerWorker).to have_received(:perform_async).with(puppet_user.id)
      end

      it "suspends the commenter when they exceed the comment-specific spam reaction threshold" do
        phishing_checker = instance_double(Ai::PhishingSignupCheck, spam?: true)
        allow(Ai::PhishingSignupCheck).to receive(:new).with(comment).and_return(phishing_checker)
        allow(Reaction).to receive(:user_has_been_given_too_many_spammy_comment_reactions?)
          .with(user: puppet_user, include_user_profile: false).and_return(true)

        expect(handler).to eq(:spam)
        expect(puppet_user.reload).to be_suspended
      end
    end
  end

  # No changes to .handle_user! tests
  describe ".handle_user!" do
    subject(:handler) { described_class.handle_user!(user: user) }

    let(:user) { shared_user }

    before do
      allow(Settings::General).to receive(:mascot_user_id) { mascot_user.id }
    end

    context "when using :more_rigorous_user_profile_spam_checking but there's no spam" do
      before do
        allow(FeatureFlag).to receive(:enabled?).with(:more_rigorous_user_profile_spam_checking).and_return(true)
      end

      it { is_expected.to eq(:not_spam) }
    end

    context "when using :more_rigorous_user_profile_spam_checking but there spam in the summary" do
      let(:user) { profiled_user }

      before do
        user.profile.update(summary: "Please Not This")
        allow(FeatureFlag).to receive(:enabled?).with(:more_rigorous_user_profile_spam_checking).and_return(true)
        allow(Settings::RateLimit).to receive(:spam_trigger_terms).and_return(["Please Not This"])
      end

      it "creates a reaction but does not suspend the user" do
        expect { handler }.to change { Reaction.where(reactable: user, category: "vomit").count }.by(1)
      end
    end

    context "when non-spammy content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(false)
      end

      it { is_expected.to eq(:not_spam) }
    end

    context "when first time spammy content" do
      before do
        allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(true)
      end

      it "creates a reaction but does not suspend the user" do
        expect { handler }.to change { Reaction.where(reactable: user, category: "vomit").count }.by(1)
      end
    end
  end

  describe ".handle_profile_update!" do
    subject(:handler) { described_class.handle_profile_update!(user: user) }

    let(:user) { shared_user }

    before do
      allow(Settings::General).to receive(:mascot_user_id) { mascot_user.id }
      stub_const("Ai::Base::DEFAULT_KEY", "present")
    end

    context "when user is already spam or suspended" do
      before do
        user.add_role(:spam)
      end

      it "skips without reactions" do
        expect(handler).to eq(:skipped)
        expect { handler }.not_to(change { Reaction.count })
      end
    end

    context "when user has more than 3 published articles" do
      before do
        # shared_user already owns shared_article, so 3 more hits the exact 4 > 3 boundary
        insert_articles(3, user_id: user.id)
      end

      it "skips and does not label" do
        expect(Ai::ProfileModerationLabeler).not_to receive(:new)
        expect(handler).to eq(:skipped)
      end
    end

    context "when user has more than 3 published comments" do
      before do
        insert_comments(4, user_id: user.id, commentable_id: 1)
      end

      it "skips without reactions" do
        expect { expect(handler).to eq(:skipped) }.not_to change(Reaction, :count)
      end
    end

    context "when label is clear_and_obvious_spam" do
      let(:user) { profiled_user }

      before do
        allow(Ai::ProfileModerationLabeler).to receive_message_chain(:new, :label).and_return("clear_and_obvious_spam")
      end

      it "adds spam role, reacts, and records an audit log with the flagged profile", :aggregate_failures do
        user.profile.update_columns(summary: "I turn your online presence into revenue.")

        expect { handler }.to change { Reaction.where(reactable: user, category: "vomit").count }.by(1)
        expect(user.reload).to be_spam

        log = AuditLog.on_user(user).find_by(category: "spam.automatic_block")
        expect(log.user_id).to eq(mascot_user.id)
        expect(log.data).to include("action" => "automatic_spam", "reason" => "profile_moderation",
                                    "label" => "clear_and_obvious_spam",
                                    "summary" => "I turn your online presence into revenue.")
      end
    end

    context "when label is clear_and_obvious_harmful" do
      let(:user) { profiled_user }

      before do
        allow(Ai::ProfileModerationLabeler).to receive_message_chain(:new, :label).and_return("clear_and_obvious_harmful")
      end

      it "suspends, reacts with a note, and records the profile snapshot in the audit log", :aggregate_failures do
        user.profile.update_columns(summary: "Harmful summary")

        expect { handler }.to change { Reaction.where(reactable: user, category: "vomit").count }.by(1)
        expect(user.reload).to be_suspended
        expect(Note.where(noteable: user, reason: "automatic_suspend").count).to eq(1)
        expect(AuditLog.on_user(user).find_by(slug: "automatic_suspended").data)
          .to include("reason" => "profile_moderation", "label" => "clear_and_obvious_harmful",
                      "summary" => "Harmful summary")
      end
    end

    context "when label is not a clear violation" do
      before do
        allow(Ai::ProfileModerationLabeler).to receive_message_chain(:new, :label).and_return("no_moderation_label")
      end

      it "returns :not_spam without reactions" do
        expect(handler).to eq(:not_spam)
        expect { handler }.not_to(change { Reaction.count })
      end
    end

    context "when no AI provider is available for profile moderation" do
      before { stub_const("Ai::Base::DEFAULT_KEY", nil) }

      it "skips without labeling" do
        allow(Ai::ProfileModerationLabeler).to receive(:new)

        expect(handler).to eq(:skipped)
        expect(Ai::ProfileModerationLabeler).not_to have_received(:new)
      end
    end

    context "when profile moderation runs on Jev without a Gemini key" do
      before do
        stub_const("Ai::Base::DEFAULT_KEY", nil)
        enable_jev_for(:profile_moderation)
        allow(Settings::RateLimit).to receive(:internal_content_description_spec).and_return(nil)
      end

      it "labels through TypeSafe and acts on a clear violation" do
        stub_jev(keyword_stuffed_identity: 0.95)

        expect { handler }.to change { Reaction.where(reactable: user, category: "vomit").count }.by(1)
        expect(user.reload).to be_spam
      end

      it "does not act on an uncertain signal" do
        stub_jev(keyword_stuffed_identity: 0.7)

        expect(handler).to eq(:not_spam)
        expect(user.reload).not_to be_spam
      end
    end

    context "when user belongs to an organization with baseline_score > 0" do
      let(:organization) { baseline_org }

      before do
        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
      end

      it "does not mark the user as spam or suspend them when profile moderation flags a clear violation" do
        labeler = instance_double(Ai::ProfileModerationLabeler, label: "clear_and_obvious_spam")
        allow(Ai::ProfileModerationLabeler).to receive(:new).with(user).and_return(labeler)

        expect { handler }.to change { Reaction.where(reactable: user, category: "vomit").count }.by(1)
        expect(user.reload).not_to be_spam
        expect(user).not_to be_suspended
      end
    end
  end

  describe ".suspend!" do
    let(:user) { shared_user }
    let(:published) { shared_article }

    def suspension_log
      AuditLog.on_user(user).find_by(category: "spam.automatic_block", slug: "automatic_suspended")
    end

    it "records the posts it unpublishes so an approved appeal can restore exactly those" do
      allow(described_class).to receive(:unpublish_all_posts_when_user_auto_suspended?).and_return(true)
      scheduled = Article.find(insert_articles(1, user_id: user.id, published_at: 1.day.from_now).first)
      insert_articles(1, user_id: user.id, published: false) # already hidden by the author

      described_class.__send__(:suspend!, user: user)

      expect(published.reload).not_to be_published
      expect(scheduled.reload).not_to be_published
      expect(suspension_log.data["unpublished_article_ids"]).to contain_exactly(published.id, scheduled.id)
    end

    it "does not record unpublished posts when posts are left published" do
      allow(described_class).to receive(:unpublish_all_posts_when_user_auto_suspended?).and_return(false)

      described_class.__send__(:suspend!, user: user)

      expect(published.reload).to be_published
      expect(suspension_log.data).not_to have_key("unpublished_article_ids")
    end

    it "never auto-suspends a user who belongs to an organization with baseline_score > 0" do
      create(:organization_membership, user: user, organization: baseline_org, type_of_user: "member")

      described_class.__send__(:suspend!, user: user)

      expect(user.reload).not_to be_suspended
      expect(suspension_log).to be_nil
    end
  end

  describe ".profile_spam_trigger_term_match?" do
    it "matches whole trigger words and plurals case-insensitively" do
      expect(described_class.profile_spam_trigger_term_match?("Best Casino Deals")).to be(true)
      expect(described_class.profile_spam_trigger_term_match?("Looking for backlinks and SEO services")).to be(true)
      expect(described_class.profile_spam_trigger_term_match?("Escorts and casinos")).to be(true)
      expect(described_class.profile_spam_trigger_term_match?("prostitution ring")).to be(true)
    end

    it "matches platform impersonation and Unicode/homoglyph obfuscated support names" do
      expect(described_class.profile_spam_trigger_term_match?("𝘿𝙚𝙫 𝙎𝙪𝙥𝙥𝙤𝙧𝙩 𝙏𝙚𝙖𝙢")).to be(true)
      expect(described_class.profile_spam_trigger_term_match?("Official account of the Dev support team")).to be(true)
      expect(described_class.profile_spam_trigger_term_match?("Suрроrt Воt")).to be(true)
    end

    it "does not false-trigger on substrings inside words or benign phrases like 'Girls Who Code'" do
      expect(described_class.profile_spam_trigger_term_match?("Abetting a friend with debugging")).to be(false)
      expect(described_class.profile_spam_trigger_term_match?("Escorted deployments to production")).to be(false)
      expect(described_class.profile_spam_trigger_term_match?("Mentor at Girls Who Code and adult educator")).to be(false)
    end
  end
end
