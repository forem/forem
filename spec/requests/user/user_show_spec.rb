require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "UserShow" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:profile, refind: true) { create(:profile, :with_DEV_info, user: user) }

  describe "GET /:slug (user)" do
    before do
      FeatureFlag.add(:subscriber_icon)
      FeatureFlag.enable(:subscriber_icon)
    end

    it "renders Person JSON-LD without email and omits the icon wrapper when the user has no icons",
       :aggregate_failures do
      user.setting.update!(display_email_on_profile: true)
      get user.path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("application/ld+json")
      doc = Nokogiri::HTML(response.body)
      response_json = JSON.parse(doc.at('script[type="application/ld+json"]').text)
      expect(response_json).to include(
        "@context" => "http://schema.org",
        "@type" => "Person",
        "mainEntityOfPage" => {
          "@type" => "WebPage",
          "@id" => URL.user(user)
        },
        "url" => URL.user(user),
        "sameAs" => [
          "https://twitter.com/#{user.twitter_username}",
          "https://github.com/#{user.github_username}",
          "http://example.com",
        ],
        "image" => user.profile_image_url_for(length: 320),
        "name" => user.name,
        "description" => user.tag_line,
      )
      expect(response_json.key?("email")).to be(false)
      expect(response.body).not_to include('class="subscription-icon"')
      title = doc.at(".js-username-container h1")
      expect(title).not_to be_nil
      expect(title.at_css("span.ml-2")).to be_nil
    end

    it "marks the articles list as a follow button container on user and organization profiles", :aggregate_failures do
      get user.path
      expect(response).to have_http_status(:ok)
      user_doc = Nokogiri::HTML(response.body)
      expect(user_doc.at_css('main#articles-list[data-follow-button-container="true"] #substories')).not_to be_nil

      org = create(:organization)
      get org.path
      expect(response).to have_http_status(:ok)
      org_doc = Nokogiri::HTML(response.body)
      expect(org_doc.at_css('main#articles-list[data-follow-button-container="true"] #substories')).not_to be_nil
    end

    context "when rendering the icons next to the profile name" do
      let(:title) { Nokogiri::HTML(response.body).at(".js-username-container h1") }

      after { FeatureFlag.remove(:community_favorites) }

      it "includes and wraps a subscription icon in a spaced span when subscribed", :aggregate_failures do
        user.add_role("base_subscriber")
        get user.path
        expect(response.body).to include('class="subscription-icon"')
        expect(title.at_css("span.ml-2 .subscription-icon")).not_to be_nil
      end

      it "renders every icon inside a single spaced span" do
        FeatureFlag.add(:community_favorites)
        FeatureFlag.enable(:community_favorites)
        user.add_role("base_subscriber")
        user.add_role(:community_leader_level_1)
        get user.path
        wrapper = title.css("span.ml-2")
        expect(wrapper.size).to eq(1)
        expect(wrapper.first.at_css(".subscription-icon")).not_to be_nil
        expect(wrapper.first.at_css(".community-leader-icon")).not_to be_nil
      end
    end

    it "does not render a key if no value is given" do
      incomplete_user = create(:user, profile_image: nil)
      get incomplete_user.path
      text = Nokogiri::HTML(response.body).at('script[type="application/ld+json"]').text
      response_json = JSON.parse(text)
      expect(response_json).not_to include("worksFor")
      expect(response_json.value?(nil)).to be(false)
      expect(response_json.value?("")).to be(false)
    end

    it "does not render json ld for internal navigation or signed-in users", :aggregate_failures do
      get "#{user.path}?i=i"
      expect(response.body).not_to include("application/ld+json")

      sign_in user
      get user.path
      expect(response.body).not_to include("application/ld+json")
    end

    it "renders signed-out User JSON-LD via ForemNative identically to Ruby fallback", :aggregate_failures do
      html_sensitive = %(Tom & "Jerry" </script><script>alert('x')</script>)
      user.update!(name: "Ada #{html_sensitive}")
      profile.update!(summary: "Bio #{html_sensitive}", website_url: "https://example.com/?a=1&b=2")

      get user.path
      expect(controller.instance_variable_get(:@user_json_ld)).to be_a(ForemNative::PreEncodedJson)
      scripts = Nokogiri::HTML(response.body).css('script[type="application/ld+json"]')
      expect(scripts.size).to eq(1)
      native_user_text = scripts.first.text

      allow(ForemNative).to receive(:serialize_user_json_ld).and_return(nil)
      get user.path
      expect(controller.instance_variable_get(:@user_json_ld)).to be_a(Hash)
      fallback_user_text = Nokogiri::HTML(response.body).at('script[type="application/ld+json"]').text
      expect(native_user_text).to eq(fallback_user_text)
    end

    it "renders signed-out Organization JSON-LD via ForemNative identically to Ruby fallback", :aggregate_failures do
      html_sensitive = %(Tom & "J" </script><script>)
      org = create(:organization, name: "Org #{html_sensitive}", summary: "Summary #{html_sensitive}")

      get "/#{org.slug}"
      expect(controller.instance_variable_get(:@organization_json_ld)).to be_a(ForemNative::PreEncodedJson)
      org_scripts = Nokogiri::HTML(response.body).css('script[type="application/ld+json"]')
      expect(org_scripts.size).to eq(1)
      native_org_text = org_scripts.first.text

      allow(ForemNative).to receive(:serialize_organization_json_ld).and_return(nil)
      get "/#{org.slug}"
      expect(controller.instance_variable_get(:@organization_json_ld)).to be_a(Hash)
      fallback_org_text = Nokogiri::HTML(response.body).at('script[type="application/ld+json"]').text
      expect(native_org_text).to eq(fallback_org_text)
    end
  end

  describe "GET /users/ID.json" do
    it "404s when user not found" do
      get user_path("NaN", format: "json")
      expect(response).to have_http_status(:not_found)
    end

    context "when user not signed in" do
      it "does not include 'suspended'" do
        get user_path(user, format: "json")
        parsed = response.parsed_body
        expect(parsed.keys).to match_array(%w[id username])
      end
    end

    context "when user **is** signed in **and** trusted" do
      let(:trusted) { create(:user, :trusted, :without_profile, profile_image: nil) }

      before do
        sign_in trusted
      end

      it "**does** include 'suspended'" do
        get user_path(user, format: "json")
        parsed = response.parsed_body
        expect(parsed.keys).to match_array(%w[id username suspended])
      end
    end
  end

  context "when redirecting inactive user in subforem" do
    let_it_be(:default_subforem) { create(:subforem, domain: "www.example.com") }
    let_it_be(:other_subforem)   { create(:subforem, domain: "other.com") }

    context "when user is 'inactive' in the current subforem" do
      after do
        RequestStore.store[:default_subforem_id] = nil
        RequestStore.store[:subforem_id] = nil
      end

      it "redirects to the user's path in the default subforem" do
        get user.path, headers: { "Host" => other_subforem.domain }
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(
          URL.url(user.username, default_subforem),
        )
      end
    end

    context "when user has pinned stories, stories, or comments for the subforem" do
      before do
        create(:article, user: user, subforem: other_subforem, with_tags: false, with_main_image: false)
      end

      after do
        RequestStore.store[:default_subforem_id] = nil
        RequestStore.store[:subforem_id] = nil
      end

      it "does not redirect away from the current subforem" do
        get user.path, headers: { "Host" => other_subforem.domain }
        expect(response).to have_http_status(:ok)
        # Or you could also ensure it does *not* redirect:
        expect(response).not_to be_redirect
      end
    end

    context "when the user has pinned stories, stories, or comments for the default subforem" do
      before do
        create(:article, user: user, subforem: default_subforem, with_tags: false, with_main_image: false)
      end

      after do
        RequestStore.store[:default_subforem_id] = nil
        RequestStore.store[:subforem_id] = nil
      end

      it "rediects away from the current subforem" do
        get user.path, headers: { "Host" => other_subforem.domain }
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(
          URL.url(user.username, default_subforem),
        )
      end
    end
  end

  describe "profile query optimizations" do
    it "queries member_organizations only once when rendering the sidebar", :aggregate_failures do
      org = create(:organization)
      admin_org = create(:organization)
      guest_org = create(:organization)
      pending_org = create(:organization)
      create(:organization_membership, user: user, organization: org, type_of_user: "member")
      create(:organization_membership, user: user, organization: admin_org, type_of_user: "admin")
      create(:organization_membership, user: user, organization: guest_org, type_of_user: "guest")
      create(:organization_membership, user: user, organization: pending_org, type_of_user: "pending")
      queries = []
      callback = ->(_n, _s, _f, _id, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      member_relation = nil
      admin_relation = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        member_relation = user.member_organizations
        admin_relation = user.admin_organizations
      end
      expect(queries).to be_empty
      expect(member_relation).to contain_exactly(org, admin_org)
      expect(admin_relation).to contain_exactly(admin_org)

      queries.clear
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get user.path
      end

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/FROM "organization_memberships"/).size).to eq(0)
      expect(queries.grep(/FROM "organizations" INNER JOIN "organization_memberships"/).size).to eq(1)
      doc = Nokogiri::HTML(response.body)
      expect(doc.css("a[href='/#{org.slug}'] h4, a[href='/#{admin_org.slug}'] h4").map(&:text))
        .to contain_exactly(org.name, admin_org.name)
      expect(doc.css("a[href='/#{guest_org.slug}'], a[href='/#{pending_org.slug}']")).to be_empty
    end

    it "loads signed-in profile comments via user_id index without heavy columns", :aggregate_failures do
      article = create(:article, user: user, with_tags: false, with_main_image: false)
      comment = create(:comment, user: user, commentable: article)
      sign_in user

      queries = []
      callback = ->(_n, _s, _f, _id, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get user.path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(article.title)
      expect(queries.grep(/SELECT 1 AS one FROM "comments"/i)).to be_empty

      comment_select_queries = queries.grep(/SELECT "comments"\."id".*FROM "comments" INNER JOIN articles/i)
      expect(comment_select_queries.size).to eq(1)
      expect(comment_select_queries.first).to include("(comments.created_at + INTERVAL '0 seconds') DESC")
      expect(comment_select_queries.first).not_to include('"body_markdown"')
      expect(comment_select_queries.first).not_to include('"semantic_embedding"')

      loaded_comment = controller.instance_variable_get(:@comments).first
      expect(loaded_comment.id).to eq(comment.id)
      expect(loaded_comment.has_attribute?(:body_markdown)).to be(false)
      expect(loaded_comment.association(:commentable)).to be_loaded
      expect(loaded_comment.commentable.has_attribute?(:body_markdown)).to be(false)
      expect(loaded_comment.commentable.has_attribute?(:processed_html)).to be(false)

      article.update_column(:published, false)
      queries.clear
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get user.path
      end

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "comments"/i).size).to eq(1)
      expect(queries.grep(/SELECT "comments"\..*FROM "comments"/i)).to be_empty
    end
  end
end
