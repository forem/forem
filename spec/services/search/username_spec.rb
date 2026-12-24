require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Search::Username, type: :service do
  before_all { RequestStore.clear! }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  def search(term, **options)
    described_class.search_documents(term, **options)
  end

  it "defines necessary constants" do
    expect(described_class::ATTRIBUTES).not_to be_nil
    expect(described_class::MAX_RESULTS).not_to be_nil
  end

  describe "::search_documents without context" do
    it "returns the expected fields and matches full and partial usernames and names", :aggregate_failures do
      user = create(:user)
      results = search(user.username)

      expect(results.first.keys).to contain_exactly(:id, :name, :profile_image_90, :username)
      expect(results.pluck(:username)).to eq([user.username])
      expect(search(user.username.first(1)).pluck(:username)).to eq([user.username])
      expect(search(user.name).pluck(:username)).to eq([user.username])
      expect(search(user.name.first(3)).pluck(:username)).to eq([user.username])
    end

    it "does not find a user given the wrong search term" do
      create(:user, username: "joao", name: "joao")

      expect(described_class.search_documents("foobar")).to be_empty
    end

    it "finds a user if their name contains quotes", :aggregate_failures do
      user = create(:user, name: "McNamara O'Hara")
      expect(described_class.search_documents(user.name)).to be_present

      user = create(:user, name: 'McNamara O"Hara')
      expect(described_class.search_documents(user.name)).to be_present
    end

    it "finds multiple users whose names have common parts", :aggregate_failures do
      alex = create(:user, username: "alex")
      alexsmith = create(:user, name: "alexsmith")
      rhymes = create(:user, username: "rhymes", name: "Non-matching Name")

      result = described_class.search_documents("ale")
      usernames = result.pluck(:username)

      expect(usernames).to include(alex.username)
      expect(usernames).to include(alexsmith.username)
      expect(usernames).not_to include(rhymes.username)
    end

    it "limits the number of results to the value of MAX_RESULTS" do
      max_results = 1
      stub_const("#{described_class}::MAX_RESULTS", max_results)

      alex = create(:user, username: "alex")
      alexsmith = create(:user, username: "alexsmith")

      results = described_class.search_documents("alex")

      expect(results.size).to eq(max_results)
      expect([alex.username, alexsmith.username]).to include(results.first[:username])
    end

    it "sanitizes the input when given slashes" do
      expect(described_class.search_documents("\\")).to eq([])
    end
  end

  describe "::search_documents with context" do
    let_it_be(:author) do
      create(:user, :without_profile, profile_image: nil, name: "Person A", username: "author")
    end
    let_it_be(:commenter) do
      create(:user, :without_profile, profile_image: nil, name: "Person B", username: "commentator")
    end
    let_it_be(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }

    before_all do
      create(:comment, user: commenter, commentable: article)
    end

    it "returns the expected fields and matches thread participants by username and name", :aggregate_failures do
      results = search("author", context: article)

      expect(results.first.keys).to contain_exactly(:id, :name, :profile_image_90, :username)
      expect(results.pluck(:username)).to eq([author.username])
      expect(search("comment", context: article).pluck(:username)).to eq([commenter.username])
      expect(search("Person A", context: article).pluck(:username)).to include(author.username)
      expect(search("Per", context: article).pluck(:username)).to contain_exactly(author.username, commenter.username)
    end

    it "returns no matches for an unknown term or a lone backslash", :aggregate_failures do
      expect(search("foobar", context: article)).to be_empty
      expect(search("\\", context: article)).to eq([])
    end

    it "finds multiple users whose names have common parts", :aggregate_failures do
      rhymes = create(:user, username: "rhymes", name: "Non-matching Name")

      result = search("Per", context: article)
      usernames = result.pluck(:username)

      expect(usernames).to include(author.username)
      expect(usernames).to include(commenter.username)
      expect(usernames).not_to include(rhymes.username)
    end

    it "limits the number of results to the value of MAX_RESULTS" do
      max_results = 1
      stub_const("#{described_class}::MAX_RESULTS", max_results)

      results = search("Per", context: article)

      expect(results.size).to eq(max_results)
    end

    it "ranks both thread participants ahead of a higher-scoring unrelated match", :aggregate_failures do
      unrelated = create(:user, username: "unrelated", name: "Person C", score: 100)

      usernames = search("Per", context: article).pluck(:username)

      expect(usernames).to contain_exactly(author.username, commenter.username, unrelated.username)
      expect(usernames.last).to eq(unrelated.username)
    end

    it "does not have authorship ranking for PodcastEpisode (yet)" do
      pod_ep = create(:podcast_episode)

      results = search("Per", context: pod_ep)

      expect(results.pluck(:username)).not_to be_empty
    end
  end

  describe "::search_documents with multi-tier priority" do
    it "orders matches by priority, recency and score while excluding the requester and negative scores",
       :aggregate_failures do
      priority = create(:user, username: "priority", name: "Match", score: 10)
      recent = create(:user, username: "recent", name: "Match", score: 50)
      high_score = create(:user, username: "highscore", name: "Match", score: 100)
      create(:user, username: "lowscore", name: "Match", score: 0)
      options = { priority_user_ids: [priority.id], recent_user_ids: [recent.id] }

      expect(search("Match", **options).pluck(:username)).to eq(%w[priority recent highscore lowscore])

      filtered = search("Match", **options, requesting_user_id: high_score.id)
      expect(filtered.pluck(:username)).to eq(%w[priority recent lowscore])

      penalized = create(:user, username: "penalized", name: "Match", score: -10)
      results = search("Match", **options, priority_user_ids: [priority.id, penalized.id])
      expect(results.pluck(:username)).to eq(%w[priority recent highscore lowscore])
    end
  end
end
