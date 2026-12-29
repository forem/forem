require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.shared_examples "notifiable failing unrelated validations and has mentions" do
  # Regression for forem/forem#24064: Mention#permission used to run the mentionable's full validation
  # suite, so a persisted notifiable failing any unrelated validation silently produced no Mention.
  it "still creates the mention and its notification", :aggregate_failures do
    invalidate_notifiable.call(notifiable)
    expect(notifiable.reload).not_to be_valid

    expect { sidekiq_perform_enqueued_jobs(only: Notifications::MentionWorker) { described_class.call(notifiable) } }
      .to change(Mention, :count).by(1)
      .and change { user.notifications.where(notifiable_type: "Mention").count }.by(1)
  end
end

RSpec.describe Mentions::CreateAll, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user3, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:mascot, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user_id: user.id, with_tags: false, with_main_image: false) }
  let_it_be(:mentioned_comment, refind: true) do
    create(:comment, body_markdown: "Hello @#{user.username}, you are cool.", user_id: user2.id, commentable: article)
  end
  let_it_be(:mentioned_article, refind: true) do
    create(:article, user_id: user2.id, with_tags: false, with_main_image: false).tap do |record|
      record.update!(body_markdown: "Hello @#{user.username}, you are cool.")
    end
  end

  let(:markdown) { "Hello, you are cool." }
  let(:mention_snippet_markdown) { "This is how I would mention `@#{user.username}` without a notification" }
  let(:mention_code_markdown) { "```\nmention a user @#{user.username} in a code block\n```" }
  let(:mention_liquid) { " A sample github\n {% github https://github.com/forem/forem/pull/ %} ..." }

  def set_markdown_and_save(notifiable, markdown)
    notifiable.update!(body_markdown: markdown)
  end

  def call_removing_notifications(notifiable)
    sidekiq_perform_enqueued_jobs(only: Notifications::RemoveAllWorker) { described_class.call(notifiable) }
  end

  def stub_liquid_mention_render
    template = instance_double(
      Liquid::Template,
      render: "<p>A sample github</p> <div class=\"ltag-github\">Embedded content @#{user.username}</div>",
    )
    allow(Liquid::Template).to receive(:parse).and_return(template)
  end

  # Mentions::CreateAll is polymorphic across Comment and Article except for Comment's
  # existing-notification guard and synchronous vs. queued dispatch; run the full matrix
  # on lightweight Comments and keep representative end-to-end Article coverage below.
  context "when notifiable is a comment" do
    let(:notifiable) { mentioned_comment }

    it "ignores plain text, code spans/blocks, liquid tags, and embedded comments, then creates mentions when added",
       :aggregate_failures do
      plain_comment = create(:comment, body_markdown: markdown, user_id: user2.id, commentable: article)
      [markdown, mention_snippet_markdown, mention_code_markdown].each do |body|
        set_markdown_and_save(plain_comment, body)
        described_class.call(plain_comment)
        expect(Mention.count).to eq(0)
      end

      set_markdown_and_save(plain_comment, "Check out: {% comment #{notifiable.id_code_generated} %}")
      expect(plain_comment.processed_html).to include("ltag__comment", "mentioned-user")
      described_class.call(plain_comment)
      expect(Mention.count).to eq(0)

      stub_liquid_mention_render
      set_markdown_and_save(plain_comment, mention_liquid)
      described_class.call(plain_comment)
      expect(Mention.count).to eq(0)

      allow(Liquid::Template).to receive(:parse).and_call_original
      set_markdown_and_save(plain_comment, "Updated to mention @#{user.username}, you are cool.")
      described_class.call(plain_comment)
      expect(Mention.where(user: user, mentionable: plain_comment).count).to eq(1)
    end

    it "creates one mention per user, enqueues comment notifications, and skips self or already-notified mentions",
       :aggregate_failures do
      comment_notification = Notification.create!(user: user, notifiable: notifiable, json_data: {})
      expect { described_class.call(notifiable) }.not_to change(Notifications::MentionWorker.jobs, :size)
      expect(Mention.where(user: user, mentionable: notifiable).count).to eq(0)
      comment_notification.destroy!

      expect { described_class.call(notifiable) }
        .to change { Mention.where(user: user, mentionable: notifiable).count }.from(0).to(1)
        .and change(Notifications::MentionWorker.jobs, :size).by(1)

      set_markdown_and_save(notifiable, "Me, Myself and I @#{user2.username}")
      described_class.call(notifiable)
      expect(Mention.where(mentionable: notifiable).count).to eq(0)

      set_markdown_and_save(notifiable, "Hello @#{user.username} @#{user.username} @#{user.username}, you rock.")
      expect { described_class.call(notifiable) }
        .to change { Mention.where(user: user, mentionable: notifiable).count }.from(0).to(1)
        .and change(Notifications::MentionWorker.jobs, :size).by(1)
    end

    it "tracks multiple mentioned users and removes mentions and notifications when mentions are deleted",
       :aggregate_failures do
      set_markdown_and_save(notifiable, "Hello @#{user.username} @#{user3.username}, you are cool.")
      described_class.call(notifiable)
      expect(Mention.where(mentionable: notifiable).pluck(:user_id)).to contain_exactly(user.id, user3.id)

      Mention.where(mentionable: notifiable).find_each do |mention|
        Notification.send_mention_notification_without_delay(mention)
      end
      expect(Notification.where(notifiable_type: "Mention").count).to eq(2)

      set_markdown_and_save(notifiable, "Hello @#{user3.username}, you are cool.")
      expect { call_removing_notifications(notifiable) }
        .to change(Mention, :count).by(-1)
        .and change { Notification.where(notifiable_type: "Mention").count }.by(-1)
      expect(Mention.where(mentionable: notifiable).pluck(:user_id)).to eq([user3.id])

      set_markdown_and_save(notifiable, markdown)
      expect { call_removing_notifications(notifiable) }
        .to change(Mention, :count).by(-1)
        .and change { Notification.where(notifiable_type: "Mention").count }.by(-1)
    end

    it_behaves_like "notifiable failing unrelated validations and has mentions" do
      let(:invalidate_notifiable) do
        ->(record) { record.update_column(:body_markdown, "#{record.body_markdown}\n\n#{'x' * 25_001}") }
      end
    end
  end

  it "sends inline notifications for articles, ignores code and liquid mentions, and cleans up removed mentions",
     :aggregate_failures do
    expect { described_class.call(mentioned_article) }
      .to change { Mention.where(user: user, mentionable: mentioned_article).count }.from(0).to(1)
      .and change { user.notifications.where(notifiable_type: "Mention").count }.from(0).to(1)

    set_markdown_and_save(mentioned_article, "#{mention_snippet_markdown}\n\n#{mention_code_markdown}")
    expect { call_removing_notifications(mentioned_article) }
      .to change(Mention, :count).by(-1)
      .and change { user.notifications.where(notifiable_type: "Mention").count }.by(-1)

    stub_liquid_mention_render
    set_markdown_and_save(mentioned_article, mention_liquid)
    described_class.call(mentioned_article)
    expect(Mention.where(mentionable: mentioned_article).count).to eq(0)
  end

  it_behaves_like "notifiable failing unrelated validations and has mentions" do
    let(:notifiable) { mentioned_article }
    let(:invalidate_notifiable) { ->(record) { record.update_column(:cached_tag_list, "a" * 127) } }
  end

  context "when re-running on a published article" do
    let(:notifiable) { mentioned_article }

    it "does not re-notify an already-mentioned user", :aggregate_failures do
      described_class.call(notifiable)

      expect { described_class.call(notifiable) }
        .not_to(change { [Mention.count, Notification.count] })

      expect(user.notifications.where(notifiable_type: "Mention").count).to eq(1)
    end

    it "does not create a notification when the mention fails to save", :aggregate_failures do
      allow(Mention).to receive(:create).and_return(Mention.new)
      allow(Rails.logger).to receive(:warn)

      expect { described_class.call(notifiable) }.not_to change(Notification, :count)
      expect(Rails.logger).to have_received(:warn).with(/could not create mention for user #{user.id}/)
    end

    it "skips notification and keeps surrounding transactions usable on concurrent duplicate inserts",
       :aggregate_failures do
      create(:mention, user: user, mentionable: notifiable)
      allow(Mention).to receive(:exists?).and_return(false)
      allow(Mention).to receive(:create) do |attrs|
        Mention.insert!(attrs.merge(created_at: Time.current, updated_at: Time.current))
      end

      ActiveRecord::Base.transaction do
        expect { described_class.call(notifiable) }.not_to change(Notification, :count)
        expect(Mention.where(user: user, mentionable: notifiable).count).to eq(1)
      end
    end
  end

  context "when author is spam or notifiable is flagged as spam" do
    let(:notifiable) { mentioned_comment }

    before do
      allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id)
    end

    it "does not create mentions when the author is marked as spam" do
      user2.add_role(:spam)
      described_class.call(notifiable)
      expect(Mention.count).to eq(0)
    end

    it "does not create mentions when the notifiable has an active mascot vomit reaction" do
      create(:reaction, user: mascot, reactable: notifiable, category: "vomit")
      described_class.call(notifiable)
      expect(Mention.count).to eq(0)
    end
  end
end
