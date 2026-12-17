require "rails_helper"

RSpec.describe Articles::SyncOrganizationReferencesWorker, type: :worker do
  let(:organization) { create(:organization) }

  include_examples "#enqueues_on_correct_queue", "low_priority", 1

  def create_article(body, factory: :published_article)
    create(factory, body_markdown: body)
  end

  it "stores the organizations a published article references" do
    article = create_article("Thanks @#{organization.slug}")

    described_class.new.perform(article.id)

    expect(article.organization_references.pluck(:organization_id, :source))
      .to eq([[organization.id, "mention"]])
  end

  it "replaces references that the article no longer makes" do
    article = create_article("Thanks @#{organization.slug}")
    described_class.new.perform(article.id)

    article.update_column(:body_markdown, "No organizations here")
    described_class.new.perform(article.id)

    expect(article.organization_references).to be_empty
  end

  it "rebuilds from the article's current row, so a late sync can't restore stale references" do
    article = create_article("Thanks @#{organization.slug}")
    described_class.sync(article.id)

    article.update_columns(published: false)
    described_class.sync(article.id)

    expect(article.organization_references).to be_empty
  end

  it "keeps no references for unpublished articles" do
    article = create_article("Thanks @#{organization.slug}", factory: :unpublished_article)

    described_class.new.perform(article.id)

    expect(article.organization_references).to be_empty
  end

  it "is enqueued when an article's body changes" do
    article = create_article("Nothing yet")

    sidekiq_assert_enqueued_with(job: described_class, args: [article.id]) do
      article.update!(body_markdown: "#{article.body_markdown}\n\nThanks @#{organization.slug}")
    end
  end
end
