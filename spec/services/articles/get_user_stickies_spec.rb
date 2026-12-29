require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::GetUserStickies, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    RequestStore.clear!
    create(:article, user: user, published: true, cached_tag_list: "ruby", with_tags: false, with_main_image: false)
  end
  let_it_be(:other_articles, refind: true) do
    RequestStore.clear!
    create_list(:article, 3, user: user, published: true, cached_tag_list: "ruby",
                             with_tags: false, with_main_image: false)
  end

  describe ".call" do
    it "returns articles with limited attributes needed by _sticky_nav" do
      result = described_class.call(article, user)
      expect(result).not_to be_empty

      sticky = result.first
      # Columns explicitly selected for _sticky_nav partial:
      expect { sticky.id }.not_to raise_error
      expect { sticky.path }.not_to raise_error
      expect { sticky.title }.not_to raise_error
      expect { sticky.cached_tag_list }.not_to raise_error
      expect { sticky.organization_id }.not_to raise_error
      expect { sticky.user_id }.not_to raise_error
      expect { sticky.subforem_id }.not_to raise_error
    end

    it "allows decorating for cached_tag_list_array (used in view)" do
      result = described_class.call(article, user)
      sticky = result.first
      # _sticky_nav calls article.decorate.cached_tag_list_array
      expect { sticky.decorate.cached_tag_list_array }.not_to raise_error
      expect(sticky.decorate.cached_tag_list_array).to be_a(Array)
    end

    it "returns at most two articles" do
      result = described_class.call(article, user)
      expect(other_articles.size).to eq(3)
      expect(result.size).to eq(2)
    end

    it "excludes the current article" do
      result = described_class.call(article, user)
      expect(result.map(&:id)).not_to include(article.id)
    end

    it "excludes archived articles" do
      other_articles.first.update_column(:archived, true)
      result = described_class.call(article, user)
      expect(result.map(&:id)).not_to include(other_articles.first.id)
    end

    it "does not load unnecessary columns" do
      result = described_class.call(article, user)
      sticky = result.first
      expect { sticky.body_markdown }.to raise_error(ActiveModel::MissingAttributeError)
      expect { sticky.processed_html }.to raise_error(ActiveModel::MissingAttributeError)
    end

    it "handles article with nil cached_tag_list without querying empty tags" do
      article.update_column(:cached_tag_list, nil)
      allow(Article).to receive(:cached_tagged_with_any).and_call_original

      result = described_class.call(article.reload, user)

      expect(result).to be_a(ActiveRecord::Relation)
      expect(result).to be_empty
      expect(Article).not_to have_received(:cached_tagged_with_any)
    end

    it "returns an empty relation when cached_tag_list only contains discuss" do
      article.update_column(:cached_tag_list, "discuss")
      allow(Article).to receive(:cached_tagged_with_any).and_call_original

      result = described_class.call(article.reload, user)

      expect(result).to be_a(ActiveRecord::Relation)
      expect(result).to be_empty
      expect(Article).not_to have_received(:cached_tagged_with_any)
    end

    it "orders published user articles by published_at descending with a matching partial index" do
      relation = described_class.call(article, user)
      index = ActiveRecord::Base.connection.indexes(:articles).detect do |idx|
        idx.name == "index_articles_on_user_id_and_published_at_for_published"
      end

      expect(relation.where_values_hash).to include("user_id" => user.id, "published" => true)
      expect(index).to have_attributes(columns: %w[user_id published_at],
                                       orders: { "published_at" => :desc },
                                       where: "(published = true)")
    end

    it "orders published organization articles by published_at descending with a matching partial index" do
      organization = create(:organization)
      org_article = create(:article, user: user, organization: organization, published: true,
                                     cached_tag_list: "ruby", with_tags: false, with_main_image: false)
      older_article = create(:article, :past, user: user, organization: organization, published: true,
                                              cached_tag_list: "ruby", past_published_at: 3.hours.ago,
                                              with_tags: false, with_main_image: false)
      newer_article = create(:article, :past, user: user, organization: organization, published: true,
                                              cached_tag_list: "ruby", past_published_at: 2.hours.ago,
                                              with_tags: false, with_main_image: false)
      relation = described_class.call(org_article, organization)
      index = ActiveRecord::Base.connection.indexes(:articles).detect do |idx|
        idx.name == "index_articles_on_org_id_and_published_at_for_published"
      end

      expect(relation.where_values_hash).to include("organization_id" => organization.id, "published" => true)
      expect(relation.map(&:id)).to eq([newer_article.id, older_article.id])
      expect(index).to have_attributes(columns: %w[organization_id published_at],
                                       orders: { "published_at" => :desc },
                                       where: "((published = true) AND (organization_id IS NOT NULL))")
    end
  end
end
