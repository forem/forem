require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Notifications::CoAuthor::Send, type: :service do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:co_author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_co_author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, published: true, co_author_ids: [co_author.id],
                     with_tags: false, with_main_image: false)
  end
  let_it_be(:unpublished_article, refind: true) do
    create(:article, user: author, published: false, co_author_ids: [co_author.id],
                     with_tags: false, with_main_image: false)
  end

  def co_authored_article(published: true)
    published ? article : unpublished_article
  end

  def co_author_notifications(article)
    Notification.where(notifiable_id: article.id, notifiable_type: "Article", action: "CoAuthor")
  end

  it "notifies a credited co-author" do
    article = co_authored_article

    expect { described_class.call(article) }
      .to change { co_author_notifications(article).count }.by(1)

    expect(co_author_notifications(article).first.user_id).to eq(co_author.id)
  end

  it "stores the article and author in the payload" do
    article = co_authored_article
    described_class.call(article)

    json_data = co_author_notifications(article).first.json_data

    expect(json_data["article"]["title"]).to eq(article.title)
    expect(json_data["user"]["id"]).to eq(author.id)
  end

  it "does not notify twice when called again" do
    article = co_authored_article
    described_class.call(article)

    expect { described_class.call(article) }
      .not_to change { co_author_notifications(article).count }
  end

  it "only notifies co-authors who do not have a notification yet" do
    article = co_authored_article
    described_class.call(article)

    article.update_columns(co_author_ids: [co_author.id, second_co_author.id])

    expect { described_class.call(article.reload) }
      .to change { co_author_notifications(article).count }.by(1)

    expect(co_author_notifications(article).pluck(:user_id))
      .to contain_exactly(co_author.id, second_co_author.id)
  end

  it "does not notify the author even if listed as a co-author" do
    article = co_authored_article
    article.update_columns(co_author_ids: [author.id])

    described_class.call(article.reload)

    expect(co_author_notifications(article).pluck(:user_id)).not_to include(author.id)
  end

  it "does nothing for an unpublished article" do
    article = co_authored_article(published: false)

    expect { described_class.call(article) }
      .not_to change { co_author_notifications(article).count }
  end

  it "sets notified_at on the created notification" do
    article = co_authored_article
    described_class.call(article)

    notification = co_author_notifications(article).first
    expect(notification.notified_at).to be_present
    expect(notification.notified_at).to be_within(5.seconds).of(Time.current)
  end

  it "handles nil co_author_ids safely" do
    article.update_columns(co_author_ids: nil)

    expect { described_class.call(article.reload) }.not_to raise_error
    expect(co_author_notifications(article)).to be_empty
  end

  it "does nothing when there are no co-authors" do
    article.update_columns(co_author_ids: [])

    expect { described_class.call(article.reload) }.not_to change(Notification, :count)
  end

  context "with co-authors who joined by invitation" do
    before { article.update_columns(co_author_ids: []) }

    it "skips co-authors who accepted after the post was published" do
      article.update_columns(published_at: 1.day.ago)
      create(:co_author_invitation, :accepted, article: article, user: co_author)

      described_class.call(article.reload)

      expect(co_author_notifications(article)).to be_empty
    end

    it "notifies co-authors who accepted before the post was published" do
      create(:co_author_invitation, :accepted, article: article, user: co_author, responded_at: 1.day.ago)

      described_class.call(article.reload)

      expect(co_author_notifications(article).pluck(:user_id)).to eq([co_author.id])
    end
  end

  context "with ForemNative bulk upsert SQL fast path and legacy fallback" do
    it "persists identical rows via the native unnest upsert and legacy fallback", :aggregate_failures do
      Time.use_zone("UTC") do
        article = co_authored_article
        article.update_columns(title: "CoAuthor <Parity> & 'Quotes' 🚀")
        frozen_now = (article.published_at + 1.minute).utc
        allow(Time).to receive(:current).and_return(frozen_now)

        generated = []
        allow(Notifications).to receive(:article_bulk_upsert_sql).and_wrap_original do |original, **kwargs|
          sql = original.call(**kwargs)
          generated << sql
          sql
        end

        described_class.call(article.reload)
        expect(generated).to contain_exactly(a_kind_of(String))
        native_attrs = co_author_notifications(article).first!.attributes.except("id")

        co_author_notifications(article).delete_all
        allow(ForemNative).to receive(:build_article_notification_bulk_upsert_sql).and_return(nil)

        described_class.call(article.reload)
        legacy_attrs = co_author_notifications(article).first!.attributes.except("id")

        expect(native_attrs).to eq(legacy_attrs)
      end
    end
  end
end
