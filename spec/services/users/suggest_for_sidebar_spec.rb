require "rails_helper"

RSpec.describe Users::SuggestForSidebar, type: :service do
  let(:user) { create(:user) }

  it "returns user suggestions" do
    tags = "html"
    article1 = create(:article, tags: tags)
    article2 = create(:article, tags: tags)
    expect(described_class.new(user, tags).suggest.to_a).to contain_exactly(article1.user, article2.user)
  end

  it "returns no user if there's not enough sample" do
    create_list(:user, 3)
    tags = create_list(:tag, 3)
    expect(described_class.new(user, tags).suggest).to be_empty
  end

  it "returns no user if not signed in" do
    tags = "html"
    expect(described_class.new(nil, tags).suggest).to be_empty
  end

  context "when caching suggestions across subforems" do
    let(:first_subforem) { create(:subforem, discoverable: true) }
    let(:second_subforem) { create(:subforem, discoverable: true) }
    let!(:first_article) { create(:article, tags: "html", subforem: first_subforem, with_main_image: false) }
    let!(:second_article) { create(:article, tags: "html", subforem: second_subforem, with_main_image: false) }

    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Subforem).to receive(:disabled_by_env?).and_return(false)
      RequestStore.store[:default_subforem_id] = first_subforem.id
      RequestStore.store[:subforem_id] = first_subforem.id
    end

    after do
      RequestStore.store[:default_subforem_id] = nil
      RequestStore.store[:subforem_id] = nil
      RequestStore.store[:root_subforem_id] = nil
    end

    it "returns authors in the current subforem after switching communities", :aggregate_failures do
      expect(described_class.call(user, "html").ids).to eq([first_article.user_id])

      RequestStore.store[:subforem_id] = second_subforem.id
      expect(described_class.call(user, "html").ids).to eq([second_article.user_id])

      RequestStore.store[:subforem_id] = nil
      expect(described_class.call(user, "html").ids).to eq([first_article.user_id])

      RequestStore.store[:subforem_id] = first_subforem.id
      expect(described_class.call(user, "html").ids).to eq([first_article.user_id])
    end

    it "keeps unfiltered suggestions separate from subforem-specific results", :aggregate_failures do
      expect(described_class.call(user, "html").ids).to eq([first_article.user_id])

      allow(Subforem).to receive(:disabled_by_env?).and_return(true)
      expect(described_class.call(user, "html").ids).to contain_exactly(first_article.user_id, second_article.user_id)

      RequestStore.store[:subforem_id] = second_subforem.id
      expect(described_class.call(user, "html").ids).to contain_exactly(first_article.user_id, second_article.user_id)

      allow(Subforem).to receive(:disabled_by_env?).and_return(false)
      expect(described_class.call(user, "html").ids).to eq([second_article.user_id])
    end

    it "distinguishes root subforem suggestions from the default context", :aggregate_failures do
      RequestStore.store[:root_subforem_id] = first_subforem.id
      allow(Subforem).to receive(:cached_discoverable_ids).and_return([first_subforem.id, second_subforem.id])
      expect(described_class.call(user, "html").ids).to contain_exactly(first_article.user_id, second_article.user_id)

      RequestStore.store[:subforem_id] = nil
      expect(described_class.call(user, "html").ids).to eq([first_article.user_id])
    end
  end
end
