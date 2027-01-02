require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Search::Tag, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:supported_tag) { create(:tag, name: "alphatag", supported: true) }
  let_it_be(:unsupported_tag) { create(:tag, name: "omegatag", supported: false) }

  describe "::search_documents" do
    it "does not find non supported tags" do
      expect(described_class.search_documents(term: unsupported_tag.name)).to be_empty
    end

    it "returns data in the expected format" do
      result = described_class.search_documents(term: supported_tag.name)

      expect(result.first.keys).to match_array(
        %i[id name class_name hotness_score rules_html supported short_summary badge bg_color_hex],
      )
    end

    it "finds a tag by its name" do
      expect(described_class.search_documents(term: supported_tag.name)).to be_present
    end

    it "finds a tag by a partial name" do
      expect(described_class.search_documents(term: supported_tag.name.first(1))).to be_present
    end

    it "finds multiple tags whose names have common parts", :aggregate_failures do
      java = create(:tag, name: "java")
      javascript = create(:tag, name: "javascript")
      ruby = create(:tag, name: "ruby")

      result = described_class.search_documents(term: "jav")
      tags = result.pluck(:name)

      expect(tags).to include(java.name)
      expect(tags).to include(javascript.name)
      expect(tags).not_to include(ruby.name)
    end

    it "order tags by decreasing hotness score" do
      tag1 = create(:tag, name: "javascript1")
      tag2 = create(:tag, name: "javascript2")
      tag1.update_column(:hotness_score, 50)
      tag2.update_column(:hotness_score, 100)

      result = described_class.search_documents(term: "jav")
      tags = result.pluck(:name)

      expect(tags).to eq([tag2.name, tag1.name])
    end
  end
end
