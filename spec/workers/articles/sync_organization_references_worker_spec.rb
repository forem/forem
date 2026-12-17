require "rails_helper"

RSpec.describe Articles::SyncOrganizationReferencesWorker, type: :worker do
  let(:organization) { create(:organization, articles_count: 1) }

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

  it "handles bigint article IDs without advisory-lock integer overflow" do
    expect { described_class.sync(2_147_483_648) }.not_to raise_error
  end

  it "is enqueued when a published article's body changes" do
    article = create_article("Nothing yet")
    described_class.clear

    sidekiq_assert_enqueued_with(job: described_class, args: [article.id]) do
      article.update!(body_markdown: "#{article.body_markdown}\n\nThanks @#{organization.slug}")
    end
  end

  it "does not enqueue when creating or editing an unpublished draft", :aggregate_failures do
    described_class.clear
    draft = create_article("Thanks @#{organization.slug}", factory: :unpublished_article)
    expect(described_class.jobs).to be_empty

    draft.update!(body_markdown: "#{draft.body_markdown}\n\nMore text")
    expect(described_class.jobs).to be_empty
  end

  it "enqueues cleanup when a published article is unpublished" do
    article = create_article("Thanks @#{organization.slug}")
    described_class.clear

    sidekiq_assert_enqueued_with(job: described_class, args: [article.id]) do
      article.update!(published: false)
    end
  end
end
