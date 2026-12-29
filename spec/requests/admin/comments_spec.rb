require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/content_manager/comments" do
  before_all { RequestStore.clear! }

  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:trusted_user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: super_admin, with_tags: false, with_main_image: false) }

  def create(name, *traits, **options)
    if name == :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    elsif name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end

    super
  end

  it_behaves_like "an InternalPolicy dependant request", Comment do
    let(:user) { regular_user }
    let(:request) { get admin_comments_path }
  end

  describe "GET /admin/content_manager/comments" do
    before { sign_in super_admin }

    it "browses default and toplast-30 pages without counting comments", :aggregate_failures do
      expect(Admin::CommentsController::COMMENTS_PER_PAGE).to eq(50)
      page_size = 2
      stub_const("Admin::CommentsController::COMMENTS_PER_PAGE", page_size)
      create_list(:comment, page_size + 1, commentable: article, user: super_admin)
      count_queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        count_queries << payload[:sql] if payload[:sql].match?(/SELECT COUNT\(.*FROM "comments"/i)
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        [nil, "toplast-30"].each do |state|
          get admin_comments_path, params: { state: state }
          first_page = Nokogiri::HTML(response.body)
          expect(response).to have_http_status(:ok)
          expect(first_page.css("article.crayons-card").size).to eq(page_size)
          expect(first_page.css('a[rel="prev"]')).to be_empty
          next_link = first_page.at_css('a[rel="next"]')
          expect(next_link).to be_present

          get next_link["href"]
          last_page = Nokogiri::HTML(response.body)
          expect(response).to have_http_status(:ok)
          expect(request.params["state"]).to eq(state)
          expect(last_page.css("article.crayons-card").size).to eq(1)
          expect(last_page.css('a[rel="prev"]')).to be_present
          expect(last_page.css('a[rel="next"]')).to be_empty

          get admin_comments_path, params: { state: state, page: 3 }
          empty_page = Nokogiri::HTML(response.body)
          expect(response).to have_http_status(:ok)
          expect(empty_page.css("article.crayons-card")).to be_empty
          expect(empty_page.at_css('a[rel="prev"]')&.[]("href")).to eq(admin_comments_path(state: state, page: 2))
          expect(empty_page.css('a[rel="next"]')).to be_empty
        end
      end

      expect(count_queries).to be_empty
    end

    it "loads only card fields and batches podcast links on a mixed page", :aggregate_failures do
      targets = [article, create(:article, user: super_admin), *create_list(:podcast_episode, 2)]
      comments = targets.map { |target| create(:comment, commentable: target, user: super_admin) }
      queries = []
      subscriber = lambda do |*, payload|
        queries << payload[:sql] unless payload[:name] == "SCHEMA"
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get admin_comments_path }

      expect(response).to have_http_status(:ok)
      cards = Nokogiri::HTML(response.body).css("article.crayons-card")
      comments.each do |comment|
        card = cards.detect { |element| element.at_css(%(a[href="#{comment.path}"])) }
        link = card&.at_css(%(a[href="#{comment.commentable.path}"]))
        expect(link&.text).to eq(comment.commentable.title)
      end

      expect(queries.grep(/FROM "podcasts"/).size).to eq(1)
      %w[comments articles podcast_episodes].each do |table|
        loads = queries.grep(/FROM "#{table}"/)
        expect(loads.size).to eq(1)
        expect(loads.first).not_to include(%("#{table}".*), "body_markdown", "semantic_embedding")
      end
    end

    it "batches privileged reaction counts and preloads favorited_by_user without N+1 queries", :aggregate_failures do
      regular_user.update!(username: "comment_favoriter")
      comments = Array.new(3) do
        comment_record = create(:comment, commentable: article, user: super_admin, favorited_by_user: regular_user)
        create(:reaction, reactable: comment_record, user: trusted_user, category: "vomit", status: "valid")
        create(:reaction, reactable: comment_record, user: trusted_user, category: "thumbsup")
        create(:reaction, reactable: comment_record, user: trusted_user, category: "thumbsdown")
        create(:reaction, reactable: comment_record, user: trusted_user, category: "like")
        comment_record
      end

      queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_comments_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("comment_favoriter")
      expect(comments.size).to eq(3)

      cards = Nokogiri::HTML(response.body).css("article.crayons-card")
      title = I18n.t("views.moderations.actions.thumb_down")
      comments.each do |comment|
        card = cards.detect { |element| element.at_css(%(a[href="#{admin_comment_path(comment.id)}"])) }
        count = card&.at_css(%(span[title="#{title}"] > span))
        expect(count&.text&.strip).to eq("1")
      end

      reaction_queries = queries.select { |sql| sql.include?('FROM "reactions"') }
      expect(reaction_queries.size).to eq(1)
    end
  end

  describe "GET /admin/content_manager/comments/:id" do
    before { sign_in super_admin }

    it "preloads privileged reactions and their users in a single reaction query", :aggregate_failures do
      target_comment = create(:comment, commentable: article, user: super_admin)
      trusted_user.update!(name: "Trusted Comment Flagger")
      quality_reactor = create(:user, :trusted, name: "Trusted Quality Reactor")
      regular_user.update!(name: "Public Comment Liker")
      create(:reaction, reactable: target_comment, user: trusted_user, category: "vomit", status: "valid")
      create(:reaction, reactable: target_comment, user: quality_reactor, category: "thumbsup")
      create(:reaction, reactable: target_comment, user: regular_user, category: "like")

      queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_comment_path(target_comment.id)
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Trusted Comment Flagger")
      expect(response.body).not_to include("Public Comment Liker")

      reaction_queries = queries.select { |sql| sql.include?('FROM "reactions"') }
      expect(reaction_queries.size).to eq(1)
      expect(reaction_queries.first).to include('"reactions"."category" IN')

      get admin_comment_path(target_comment.id), params: { tab: "quality_reactions" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Trusted Quality Reactor")
    end
  end

  describe "support admin access" do
    let_it_be(:comment, refind: true) { create(:comment, commentable: article, user: super_admin) }

    context "when the user is a support admin" do
      before { sign_in create(:user, :support_admin) }

      it "allows access to index and show but forbids unfavoriting a comment", :aggregate_failures do
        get admin_comments_path
        expect(response).to have_http_status(:success)

        get admin_comment_path(comment.id)
        expect(response).to have_http_status(:success)

        expect do
          delete unfavorite_admin_comment_path(comment.id)
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when the user has no admin role", :proper_status do
      before { sign_in regular_user }

      it "does not allow access to an individual comment" do
        get admin_comment_path(comment.id)
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
