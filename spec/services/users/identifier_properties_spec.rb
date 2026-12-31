require "rails_helper"

RSpec.describe "Identifier normalization property invariants" do # rubocop:disable RSpec/DescribeClass
  describe Users::UsernameGenerator do
    let(:null_detector) { Class.new { def self.exists?(_slug) = false } }

    it "always generates a valid, non-reserved username across 500 randomized inputs" do
      rng = Random.new(202_606)
      fragments = [
        "", "   ", nil, "!!!", "admin", "login", "support", "settings", "signout",
        "🔥🚀", "日本語ユーザー", "a", "user.name+tag", "Valid_User_123", "x" * 60
      ]

      500.times do |i|
        candidates = Array.new(rng.rand(0..3)) { fragments.sample(random: rng) }
        result = described_class.call(candidates, detector: null_detector)

        expect(result).to be_a(String), "Non-string username at #{i} for #{candidates.inspect}"
        expect(result.length).to be >= 2, "Too-short username at #{i}: #{result.inspect}"
        expect(result).to match(/\A[0-9a-z_]+\z/), "Invalid chars at #{i}: #{result.inspect}"
        expect(ReservedWords.all).not_to include(result), "Reserved word returned at #{i}: #{result.inspect}"
      end
    end
  end

  describe Article do
    it "always generates a non-empty URL-safe slug across 300 randomized titles", :aggregate_failures do
      author = create(:user, :without_profile, profile_image: nil)
      sample_article = build(:published_article, user: author, title: "Hello World", slug: nil, tag_list: "")
      sample_article.valid?
      expect(sample_article.slug).to match(/\A[0-9a-z\-_]+\z/)

      rng = Random.new(303_707)
      fragments = [
        "Hello World", "a" * 120, "!!!???...", "🔥🚀✨", "日本語のタイトル",
        "C++ & C# <script>alert(1)</script>", "foo---bar___baz", "   spaced   "
      ]

      300.times do |i|
        title = Array.new(rng.rand(1..2)) { fragments.sample(random: rng) }.join(" ")
        article = described_class.new(title: title, published: true, slug: nil)
        article.run_callbacks(:validation)

        expect(article.slug).to be_present, "Blank slug at #{i} for title #{title.inspect}"
        expect(article.slug).to match(/\A[0-9a-z\-_]+\z/), "Unsafe slug at #{i}: #{article.slug.inspect}"
        expect(article.slug.bytesize).to be <= 255, "Oversized slug at #{i}: #{article.slug.bytesize} bytes"
      end
    end
  end
end
