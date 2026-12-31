require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Ai::ArticleQualityAssessor, type: :service do
  let_it_be(:user) do
    RequestStore.clear!
    create(:user, :trusted, :without_profile, profile_image: nil)
  end
  let_it_be(:spam_user) { create(:user, :spam, :without_profile, profile_image: nil) }
  let_it_be(:regular_user) { create(:user, :without_profile, profile_image: nil) }
  let(:ai_client) { instance_double(Ai::Base) }

  before do
    allow(Ai::Base).to receive(:new).and_return(ai_client)
    # Mock the community description settings
    allow(Settings::RateLimit).to receive(:internal_content_description_spec).and_return(nil)
    allow(Settings::Community).to receive(:community_description)
      .and_return("A community for developers to share knowledge and experiences.")
  end

  describe "#assess" do
    context "when no articles are provided" do
      it "returns nil for both best and worst" do
        result = described_class.new([]).assess
        expect(result).to eq({ best: nil, worst: nil })
      end
    end

    context "when only one article is provided" do
      let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

      it "returns the same article for both best and worst" do
        result = described_class.new([article]).assess
        expect(result).to eq({ best: article, worst: article })
      end
    end

    # rubocop:disable RSpec/NestedGroups
    context "when multiple articles are provided" do
      let_it_be(:high_quality_article) do
        create(:article,
               user: user,
               title: "How to Build a Great Community: A Comprehensive Guide",
               body_markdown: "---\ntitle: How to Build a Great Community: A Comprehensive Guide\n" \
                              "published: true\n---\n\nThis is a detailed tutorial with code examples.\n\n" \
                              "```ruby\ndef hello_world\n  puts 'Hello, World!'\nend\n```\n\n" \
                              "This guide will help you understand the fundamentals.",
               with_tags: false, with_main_image: false,
               score: 50,
               comments_count: 10,
               public_reactions_count: 25,
               reading_time: 8)
      end

      let_it_be(:low_quality_article) do
        create(:article,
               user: spam_user,
               title: "BUY NOW!!!",
               body_markdown: "---\ntitle: BUY NOW!!!\npublished: true\n---\n\n" \
                              "CLICK HERE TO GET AMAZING DEALS!!! LIMITED TIME OFFER!!! " \
                              "[Buy Now](https://spam-site.com) [Sign Up](https://another-spam.com) !!!",
               with_tags: false, with_main_image: false,
               score: 5,
               comments_count: 1,
               public_reactions_count: 2,
               reading_time: 1)
      end

      let_it_be(:medium_quality_article) do
        create(:article,
               user: regular_user,
               title: "Some Article",
               body_markdown: "---\ntitle: Some Article\npublished: true\n---\n\n" \
                              "This is a regular article with some content.",
               with_tags: false, with_main_image: false,
               score: 20,
               comments_count: 5,
               public_reactions_count: 10,
               reading_time: 3)
      end

      let(:articles) { [high_quality_article, low_quality_article, medium_quality_article] }

      context "when AI responds successfully" do
        before do
          allow(ai_client).to receive(:call).and_return("1,2") # Article 1 is best, Article 2 is worst
        end

        it "uses AI to identify best and worst articles" do
          result = described_class.new(articles).assess

          expect(result[:best]).to eq(high_quality_article)
          expect(result[:worst]).to eq(low_quality_article)
        end

        it "calls the AI with a properly formatted prompt", :aggregate_failures do
          allow(ai_client).to receive(:call) do |prompt|
            expect(prompt).to include("Analyze the following 3 articles")
            expect(prompt).to include("Community Context:")
            expect(prompt).to include("A community for developers to share knowledge and experiences.")
            expect(prompt).to include("Article 1:")
            expect(prompt).to include("Article 2:")
            expect(prompt).to include("Article 3:")
            expect(prompt).to include("Authentic Human Connection")
            expect(prompt).to include("Community Relevance")
            expect(prompt).to include("Respond with only the two numbers separated by a comma:")
            "1,2"
          end

          described_class.new(articles).assess
          expect(ai_client).to have_received(:call)
        end
      end

      context "when AI responds with different indices" do
        before do
          allow(ai_client).to receive(:call).and_return("3,1") # Article 3 is best, Article 1 is worst
        end

        it "correctly maps AI response to articles" do
          result = described_class.new(articles).assess

          expect(result[:best]).to eq(medium_quality_article)
          expect(result[:worst]).to eq(high_quality_article)
        end
      end

      context "when internal_content_description_spec is available" do
        before do
          allow(Settings::RateLimit).to receive_messages(
            internal_content_description_spec: "A specialized community for Ruby developers",
            expanded_content_advisement_spec: "The DEV Content Playbook: value authentic voice.",
          )
          allow(ai_client).to receive(:call).and_return("1,2")
        end

        it "uses the internal content description and expanded advisement in the prompt" do
          allow(ai_client).to receive(:call) do |prompt|
            expect(prompt).to include("Community Context:")
            expect(prompt).to include("A specialized community for Ruby developers")
            expect(prompt).to include("The DEV Content Playbook: value authentic voice.")
            expect(prompt).not_to include("A community for developers to share knowledge and experiences.")
            "1,2"
          end

          described_class.new(articles).assess
          expect(ai_client).to have_received(:call)
        end
      end

      context "when subforem_id is provided" do
        before do
          allow(Settings::RateLimit).to receive(:internal_content_description_spec)
            .with(subforem_id: 123).and_return("Subforem-specific description")
          allow(ai_client).to receive(:call).and_return("1,2")
        end

        it "uses subforem-specific community description" do
          allow(ai_client).to receive(:call) do |prompt|
            expect(prompt).to include("Community Context:")
            expect(prompt).to include("Subforem-specific description")
            expect(prompt).not_to include("A community for developers to share knowledge and experiences.")
            "1,2"
          end

          described_class.new(articles, subforem_id: 123).assess
          expect(ai_client).to have_received(:call)
        end
      end

      context "when AI response is malformed" do
        before do
          allow(ai_client).to receive(:call).and_return("invalid response")
        end

        it "falls back to score-based assessment" do
          result = described_class.new(articles).assess

          # Should fall back to highest score = best, lowest score = worst
          expect(result[:best]).to be_nil
          expect(result[:worst]).to be_nil
        end
      end

      context "when AI response has invalid indices" do
        before do
          allow(ai_client).to receive(:call).and_return("5,10") # Invalid indices
        end

        it "falls back to score-based assessment" do
          result = described_class.new(articles).assess

          # Should fall back to highest score = best, lowest score = worst
          expect(result[:best]).to be_nil
          expect(result[:worst]).to be_nil
        end
      end

      context "when AI raises an error" do
        before do
          allow(ai_client).to receive(:call).and_raise(StandardError, "API Error")
        end

        it "falls back to score-based assessment" do
          result = described_class.new(articles).assess

          # Should fall back to highest score = best, lowest score = worst
          expect(result[:best]).to be_nil
          expect(result[:worst]).to be_nil
        end

        it "logs the error" do
          allow(Rails.logger).to receive(:error)

          described_class.new(articles).assess

          expect(Rails.logger).to have_received(:error).with(/Article Quality Assessment failed/)
        end
      end

      context "when articles have trustworthiness credentials" do
        let(:verified_org) { create(:organization, verified: true) }
        let(:premium_user) { create(:user, :without_profile, profile_image: nil) }
        let!(:trusted_article) do
          allow(premium_user).to receive(:base_subscriber?).and_return(true)
          create(:article, user: premium_user, organization: verified_org, title: "Highly Trustworthy Article",
                           with_tags: false, with_main_image: false)
        end
        let(:articles) { [trusted_article, low_quality_article] }

        before do
          allow(ai_client).to receive(:call).and_return("1,2")
        end

        it "includes the author trustworthiness profile in the prompt text" do
          allow(ai_client).to receive(:call) do |prompt|
            expect(prompt).to include("Author/Publisher Background:")
            expect(prompt).to include("published by a verified organization")
            expect(prompt).to include("written by a DEV++ subscriber")
            "1,2"
          end

          described_class.new(articles).assess
          expect(ai_client).to have_received(:call)
        end
      end
    end
    # rubocop:enable RSpec/NestedGroups
  end

  describe "#author_trustworthiness_profile" do
    let(:assessor) { described_class.new([]) }

    context "when user is nil" do
      it "returns nil" do
        article = instance_double(Article, user: nil)
        expect(assessor.__send__(:author_trustworthiness_profile, article)).to be_nil
      end
    end

    context "when user has no trustworthiness credentials" do
      it "returns nil" do
        regular_user = instance_double(User, base_subscriber?: false, trusted?: false, score: 0)
        article = instance_double(Article, user: regular_user, organization: nil)
        expect(assessor.__send__(:author_trustworthiness_profile, article)).to be_nil
      end
    end

    context "when article is from a verified organization" do
      it "includes the verified organization factor in the profile" do
        org = instance_double(Organization, verified?: true)
        regular_user = instance_double(User, base_subscriber?: false, trusted?: false, score: 0)
        article = instance_double(Article, user: regular_user, organization: org)

        profile = assessor.__send__(:author_trustworthiness_profile, article)
        expect(profile).to include("published by a verified organization")
        expect(profile).to include("err on the side of treating this article as good quality")
      end
    end

    context "when user is a DEV++ subscriber" do
      it "includes the DEV++ subscriber factor in the profile" do
        dev_user = instance_double(User, base_subscriber?: true, trusted?: false, score: 0)
        article = instance_double(Article, user: dev_user, organization: nil)

        profile = assessor.__send__(:author_trustworthiness_profile, article)
        expect(profile).to include("written by a DEV++ subscriber")
      end
    end

    context "when user is a trusted member" do
      it "includes the trusted member factor in the profile" do
        trusted_user = instance_double(User, base_subscriber?: false, trusted?: true, score: 0)
        article = instance_double(Article, user: trusted_user, organization: nil)

        profile = assessor.__send__(:author_trustworthiness_profile, article)
        expect(profile).to include("written by a trusted member of the community")
      end
    end

    context "when user has high scores" do
      it "handles established user score (>100)" do
        reputable_user = instance_double(User, base_subscriber?: false, trusted?: false, score: 150)
        article = instance_double(Article, user: reputable_user, organization: nil)

        profile = assessor.__send__(:author_trustworthiness_profile, article)
        expect(profile).to include("written by an established user with a solid reputation (user score: 150)")
      end

      it "handles exceptionally reputable user score (>500)" do
        super_user = instance_double(User, base_subscriber?: false, trusted?: false, score: 600)
        article = instance_double(Article, user: super_user, organization: nil)

        profile = assessor.__send__(:author_trustworthiness_profile, article)
        expect(profile).to include("written by an exceptionally reputable user (user score: 600)")
      end
    end

    context "when multiple criteria are met" do
      it "combines them into a sentence" do
        org = instance_double(Organization, verified?: true)
        super_user = instance_double(User, base_subscriber?: true, trusted?: true, score: 600)
        article = instance_double(Article, user: super_user, organization: org)

        profile = assessor.__send__(:author_trustworthiness_profile, article)
        expect(profile).to include(
          "published by a verified organization, written by a DEV++ subscriber, " \
          "written by a trusted member of the community, and written by an " \
          "exceptionally reputable user (user score: 600)",
        )
      end
    end
  end

  describe "#assess with Jev selected" do
    let_it_be(:jev_article_ids) do
      Array.new(4) do |index|
        author = create(:user, :without_profile, profile_image: nil)
        create(:article, user: author, title: "Jev article #{index}", with_tags: false, with_main_image: false).id
      end
    end
    let(:articles) { Article.includes(:user).where(id: jev_article_ids).order(:id).to_a }

    before { enable_jev_for(:article_quality_ranking) }

    # Dimension Scores run 0-3. Each article is scored in its own request.
    def stub_scores(by_title)
      stub_jev do |state|
        position = by_title.fetch(state[:article][:title])
        { human_connection: position, community_value: position, engagement: position, authenticity: position }
          .merge(by_title.fetch("#{state[:article][:title]} flags", {}))
      end
    end

    it "scores each article separately and ranks them in code" do
      requests = stub_scores(
        "Jev article 0" => 1.0, "Jev article 1" => 3.0, "Jev article 2" => 0.5, "Jev article 3" => 2.0,
      )

      result = described_class.new(articles).assess

      expect(Ai::Base).not_to have_received(:new)
      expect(requests.size).to eq(4)
      expect(requests.map { |request| request[:state][:article][:title] }).to match_array(articles.map(&:title))
      expect(result).to eq(best: articles[1], worst: articles[2])
    end

    it "sinks articles with a clear red flag" do
      stub_scores(
        "Jev article 0" => 3.0, "Jev article 0 flags" => { dishonest_promotion: 0.9 },
        "Jev article 1" => 3.0, "Jev article 2" => 2.0, "Jev article 3" => 2.5
      )

      result = described_class.new(articles).assess

      expect(result).to eq(best: articles[1], worst: articles[0])
    end

    it "does not pick a trusted author as worst without a red flag" do
      articles[2].user.add_role(:trusted)
      stub_scores("Jev article 0" => 1.0, "Jev article 1" => 3.0, "Jev article 2" => 0.5, "Jev article 3" => 2.0)

      expect(described_class.new(articles).assess[:worst]).to eq(articles[0])
    end

    it "skips articles whose evaluation fails and falls back when too few remain" do
      client = instance_double(Ai::TypeSafe::Client)
      allow(Ai::TypeSafe::Client).to receive(:new).and_return(client)
      allow(client).to receive(:evaluate).and_raise(Ai::TypeSafe::Client::Error, "overloaded")

      expect(described_class.new(articles).assess).to eq(best: nil, worst: nil)
    end
  end
end
