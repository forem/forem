require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Homepage::FetchTagFlares, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }

  describe ".call" do
    it "returns an empty hash if no flare tag is found" do
      second_article = build_stubbed(
        :article,
        id: article.id + 1,
        user: author,
        with_tags: false,
        with_main_image: false,
        cached_tag_list: "",
      )

      result = described_class.call([article, second_article])
      expect(result).to be_empty
    end

    it "returns an empty hash if given articles with nil cached_tag_list" do
      article.update_columns(cached_tag_list: nil)

      result = described_class.call(Article.where(id: article.id))
      expect(result).to be_empty
    end

    it "returns an empty hash if given articles with empty cached_tag_list" do
      article.update_columns(cached_tag_list: "")

      result = described_class.call(Article.where(id: article.id))
      expect(result).to be_empty
    end

    it "returns the correct data structure for a flare tag", :aggregate_failures do
      bg_color_hex = "#ff0033"
      text_color_hex = "#00ff33"
      tag = create(
        :tag,
        name: Constants::Tags::FLARE_TAG_NAMES.first,
        bg_color_hex: bg_color_hex,
        text_color_hex: text_color_hex,
      )

      article.update_columns(cached_tag_list: tag.name)
      second_article = build_stubbed(
        :article,
        id: article.id + 1,
        user: author,
        with_tags: false,
        with_main_image: false,
        cached_tag_list: "foobar",
      )

      result = described_class.call([article, second_article])

      expect(result.size).to eq(1)
      expect(result.keys.first).to eq(article.id)
      expected_result = { "bg_color_hex" => bg_color_hex, "text_color_hex" => text_color_hex, "name" => tag.name }
      expect(result[article.id]).to eq(expected_result)
    end

    it "does not re-query articles when passed an already-loaded relation or query tags when no flare tags match" do
      article.update_columns(cached_tag_list: "foobar")
      loaded_relation = Article.where(id: article.id).select(:id, :cached_tag_list).load

      queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        queries << sql if (sql.include?('"articles"') || sql.include?('"tags"')) && !payload[:cached]
      end

      result = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        result = described_class.call(loaded_relation)
      end

      expect(result).to eq({})
      expect(queries).to be_empty
    end
  end
end
