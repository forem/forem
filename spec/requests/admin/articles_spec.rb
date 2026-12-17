require "rails_helper"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/content_manager/articles" do
  let(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: super_admin, with_tags: false, with_main_image: false) }

  it_behaves_like "an InternalPolicy dependant request", Article do
    let(:request) { get admin_articles_path }
  end

  describe "GET /admin/content_manager/articles" do
    before { sign_in super_admin }

    it "browses hot, chronological, and top-3 pages without counting articles", :aggregate_failures do
      base_attributes = article.attributes.except("id", "tag_list")
      Article.insert_all!(
        Array.new(50) do |index|
          slug = "admin-page-post-#{index}"
          base_attributes.merge(
            "title" => "Admin Page Post #{index}",
            "slug" => slug,
            "path" => "/#{super_admin.username}/#{slug}",
          )
        end,
      )
      count_queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        count_queries << payload[:sql] if payload[:sql].match?(/SELECT COUNT\(.*FROM "articles"/i)
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        { nil => 30, "chronological" => 50, "top-3" => 50 }.each do |state, page_size|
          get admin_articles_path, params: { state: state }
          first_page = Nokogiri::HTML(response.body)
          expect(response).to have_http_status(:ok)
          expect(first_page.css(".js-individual-article").size).to eq(page_size)
          expect(first_page.css('a[rel="prev"]')).to be_empty
          next_link = first_page.at_css('a[rel="next"]')
          expect(next_link).to be_present

          get next_link["href"]
          last_page = Nokogiri::HTML(response.body)
          expect(response).to have_http_status(:ok)
          expect(request.params["state"]).to eq(state)
          expect(last_page.css(".js-individual-article").size).to eq(51 - page_size)
          expect(last_page.css('a[rel="prev"]')).to be_present
          expect(last_page.css('a[rel="next"]')).to be_empty

          get admin_articles_path, params: { state: state, page: 3 }
          empty_page = Nokogiri::HTML(response.body)
          expect(response).to have_http_status(:ok)
          expect(empty_page.css(".js-individual-article")).to be_empty
          expect(empty_page.at_css('a[rel="prev"]')&.[]("href")).to eq(admin_articles_path(state: state, page: 2))
          expect(empty_page.css('a[rel="next"]')).to be_empty
        end
      end

      expect(count_queries.size).to eq(0)
    end

    it "batches reaction counts and preloads associations without per-article N+1 queries", :aggregate_failures do
      note_author = create(:user, :without_profile, profile_image: nil, username: "mod_note_author")
      trusted_user = create(:user, :trusted, :without_profile, profile_image: nil)
      articles = Array.new(3) do
        author = create(:user, :warned, :without_profile, profile_image: nil)
        Note.create!(noteable: author, author: note_author, content: "Moderator note on author", reason: "warned")
        post_record = create(:article, user: author, with_tags: false, with_main_image: false)
        create(:reaction, reactable: post_record, user: trusted_user, category: "vomit", status: "valid")
        create(:reaction, reactable: post_record, user: trusted_user, category: "thumbsup")
        post_record
      end

      queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_articles_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Moderator note on author", "mod_note_author")
      expect(articles.size).to eq(3)

      article_queries = queries.select { |sql| sql.include?('FROM "articles"') }
      reaction_queries = queries.select { |sql| sql.include?('FROM "reactions"') }
      note_queries = queries.select { |sql| sql.include?('FROM "notes"') }
      context_note_queries = queries.select { |sql| sql.include?('FROM "context_notes"') }
      warned_role_count_queries = queries.select { |sql| sql.include?('FROM "roles"') && sql.include?("COUNT(*)") }

      expect(article_queries).not_to be_empty
      expect(article_queries).to all(satisfy do |s|
        s.exclude?("body_markdown") && s.exclude?("processed_html") && !s.match?(/\bSELECT\s+(?:"articles"\.)?\*/i)
      end)
      expect(reaction_queries.size).to eq(1)
      expect(note_queries.size).to eq(1)
      expect(context_note_queries.size).to eq(1)
      expect(warned_role_count_queries).to be_empty
    end
  end

  describe "page view counts" do
    before do
      sign_in super_admin
      article.update_column(:page_views_count, 12_345)
    end

    it "shows the exact total page views on the article list and the article page", :aggregate_failures do
      get admin_articles_path, params: { state: "chronological" }
      expect(response.body).to include("12,345 views")

      get admin_article_path(article.id)
      expect(response.body).to include("12,345 views")
    end
  end

  describe "GET /admin/content_manager/articles/:id" do
    before { sign_in super_admin }

    it "trims article columns, scopes active tab reactions, and caches author notes", :aggregate_failures do
      author = create(:user, :warned, :without_profile, profile_image: nil)
      note_author = create(:user, :without_profile, profile_image: nil, username: "show_note_author")
      Note.create!(noteable: author, author: note_author, content: "Show page author note", reason: "note")
      target_article = create(:article, user: author, with_tags: false, with_main_image: false)
      flagger = create(:user, :trusted, :without_profile, profile_image: nil, name: "Trusted Flagger")
      quality_reactor = create(:user, :trusted, :without_profile, profile_image: nil, name: "Quality Reactor")
      public_liker = create(:user, :without_profile, profile_image: nil, name: "Public Liker")
      create(:reaction, reactable: target_article, user: flagger, category: "vomit", status: "valid")
      create(:reaction, reactable: target_article, user: quality_reactor, category: "thumbsup")
      create(:reaction, reactable: target_article, user: public_liker, category: "like")

      memory_cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_cache)

      queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_article_path(target_article.id)
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Trusted Flagger", "Show page author note", "show_note_author")
      expect(response.body).not_to include("Quality Reactor", "Public Liker")

      article_queries = queries.select { |sql| sql.include?('FROM "articles"') }
      reaction_queries = queries.select { |sql| sql.include?('FROM "reactions"') }
      note_queries = queries.select { |sql| sql.include?('FROM "notes"') }

      expect(article_queries).not_to be_empty
      expect(article_queries).to all(satisfy do |s|
        s.exclude?("body_markdown") && s.exclude?("processed_html") && !s.match?(/\bSELECT\s+(?:"articles"\.)?\*/i)
      end)
      expect(reaction_queries.size).to eq(2)
      expect(reaction_queries.first).to include("GROUP BY")
      expect(reaction_queries.last).to include("LIMIT")
      expect(note_queries.size).to eq(1)

      # Warm cache avoids re-scanning the unindexed notes table and switches cleanly to quality_reactions tab
      queries.clear
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_article_path(target_article.id, tab: :quality_reactions)
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Quality Reactor", "Show page author note")
      expect(response.body).not_to include("Trusted Flagger", "Public Liker")
      expect(queries.select { |sql| sql.include?('FROM "notes"') }).to be_empty
    end

    it "paginates flags beyond 100 so older flags remain reachable", :aggregate_failures do
      now = Time.current
      flagger_ids = User.insert_all!(
        Array.new(101) do |i|
          { username: "flagger_#{i}", email: "flagger_#{i}@example.com", name: i.zero? ? "Oldest Flag" : "Flag #{i}",
            encrypted_password: super_admin.encrypted_password, created_at: now, updated_at: now }
        end,
        returning: %w[id],
      ).rows.flatten
      Reaction.insert_all!(
        flagger_ids.map do |uid|
          { user_id: uid, reactable_id: article.id, reactable_type: "Article", category: "vomit", status: "valid",
            points: -10.0, created_at: now, updated_at: now }
        end,
      )

      get admin_article_path(article.id)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Flag 100")
      expect(response.body).not_to include("Oldest Flag")
      next_link = Nokogiri::HTML(response.body).at_css('nav.admin-pagination a[rel="next"]')
      expect(next_link).to be_present
      get next_link["href"]
      page2 = Nokogiri::HTML(response.body)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Oldest Flag")
      expect(page2.at_css('nav.admin-pagination a[rel="prev"]')).to be_present
      expect(page2.at_css('nav.admin-pagination a[rel="next"]')).to be_nil
    end
  end

  context "when updating an article via /admin/content_manager/articles" do
    before do
      sign_in super_admin
    end

    it "lets an admin hide and restore billboard locations and purges the article after commit", :aggregate_failures do
      path = admin_article_path(article.id)
      checkbox_selector = 'input[type="checkbox"][name="article[hidden_billboard_locations][]"]'

      get path
      doc = Nokogiri::HTML(response.body)
      checkboxes = doc.css(checkbox_selector)
      expect(checkboxes.map { |cb| cb.attr("value") }).to eq(Billboard::POST_PLACEMENTS)
      expect(checkboxes.all? { |cb| cb.attr("checked").nil? }).to be(true)

      allow(EdgeCache::PurgeByKey).to receive(:call)

      Article.transaction(requires_new: true) do
        patch path, params: { article: { hidden_billboard_locations: ["", "post_sidebar", "post_fixed_bottom"] } }
        expect(EdgeCache::PurgeByKey).not_to have_received(:call).with(article.record_key)
      end
      expect(response).to redirect_to(path)
      expect(article.reload.hidden_billboard_locations).to eq(%w[post_fixed_bottom post_sidebar])
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(article.record_key).once

      get path
      checked_values = Nokogiri::HTML(response.body).css("#{checkbox_selector}[checked]").map { |cb| cb.attr("value") }
      expect(checked_values).to eq(%w[post_fixed_bottom post_sidebar])

      # Updating another field without sending hidden_billboard_locations preserves the setting
      patch path, params: { article: { featured: true } }
      expect(response).to redirect_to(path)
      expect(article.reload.hidden_billboard_locations).to eq(%w[post_fixed_bottom post_sidebar])

      # Unchecking all checkboxes sends only the hidden empty value and clears the array
      patch path, params: { article: { hidden_billboard_locations: [""] } }
      expect(response).to redirect_to(path)
      expect(article.reload.hidden_billboard_locations).to eq([])
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(article.record_key).at_least(:twice)
    end

    it "rejects unknown billboard locations", :aggregate_failures do
      path = admin_article_path(article.id)

      patch path, params: { article: { hidden_billboard_locations: ["", "sidebar_left"] } }

      expect(response).to redirect_to(path)
      expect(flash[:danger]).to include("sidebar_left")
      expect(article.reload.hidden_billboard_locations).to eq([])
    end

    it "allows an Admin to add a co-author or multiple co-authors to an individual article", :aggregate_failures do
      expect do
        article.update_columns(co_author_ids: [1])
      end.to change(article, :co_author_ids).from([]).to([1])

      article.update_columns(co_author_ids: [2, 3])
      expect(article.co_author_ids).to eq([2, 3])
    end

    it "allows an Admin to update the author" do
      allow(NotificationSubscriptions::UpdateWorker).to receive(:perform_async)
      new_author = create(:user, :without_profile, profile_image: nil)

      patch admin_article_path(article.id), params: { article: { user_id: new_author.id } }
      expect(article.reload.user_id).to eq(new_author.id)
      expect(NotificationSubscriptions::UpdateWorker).to have_received(:perform_async)
    end

    it "allows an Admin to mark an article as approved and creates an audit log on update", :aggregate_failures do
      Audit::Subscribe.listen(:moderator)

      expect do
        patch admin_article_path(article.id), params: { article: { approved: true } }
      end.to change { article.reload.approved }.to(true)
        .and change(AuditLog, :count).by(1)
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "allows an Admin to mark an article as featured" do
      expect do
        patch admin_article_path(article.id), params: { article: { featured: true } }
      end.to change { article.reload.featured }.to(true)
    end

    it "allows an Admin to mark an article as pinned" do
      decorated_article = article.decorate

      expect do
        post pin_admin_article_path(article.id)
      end.to change { decorated_article.pinned? }.to(true)
    end

    it "allows an Admin to update the published at datetime for an article" do
      updated_published_at = article.published_at - 5.hours
      expect do
        patch admin_article_path(article.id), params: { article: {
          "published_at(1i)": updated_published_at.year,
          "published_at(2i)": updated_published_at.month,
          "published_at(3i)": updated_published_at.day,
          "published_at(4i)": updated_published_at.hour,
          "published_at(5i)": updated_published_at.min,
          "published_at(6i)": updated_published_at.sec
        } }
      end.to change { article.reload.published_at }.to(DateTime.parse(updated_published_at.to_s))
    end

    it "allows an Admin to update an article's context_notes" do
      context_note = create(:context_note, article: article,
                                           body_markdown: "Original markdown note that is long enough")

      expect do
        patch admin_article_path(article.id), params: { article: { context_notes_attributes: {
          "0" => { id: context_note.id, body_markdown: "Updated markdown note that is long enough" }
        } } }
      end.to change { context_note.reload.body_markdown }.to("Updated markdown note that is long enough")
    end
  end

  context "when unpinning an article" do
    before do
      sign_in super_admin
    end

    it "responds with :not_found with an invalid article id" do
      expect { delete unpin_admin_article_path(9999) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "allows an admin to unpin an article and creates an audit log", :aggregate_failures do
      Audit::Subscribe.listen(:moderator)
      PinnedArticle.set(article)

      expect do
        delete unpin_admin_article_path(article.id)
      end.to change(AuditLog, :count).by(1)

      expect(PinnedArticle.exists?).to be(false)
      expect(response).to redirect_to(admin_article_path(article.id))
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "allows an admin to unpin an article via Ajax", :aggregate_failures do
      PinnedArticle.set(article)

      delete unpin_admin_article_path(article.id), xhr: true

      expect(PinnedArticle.exists?).to be(false)
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include('data-controller="article"')
    end
  end
end
