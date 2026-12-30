require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe LinkTag, type: :liquid_tag do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) do
    create(:user, :without_profile, username: "username45", name: "Chase Danger", profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    create(:article, user_id: user.id, title: "test this please", tags: "html, rss, css", with_main_image: false)
  end
  let_it_be(:org) { create(:organization) }
  let_it_be(:org_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:org_article, refind: true) do
    create(:article, user_id: org_user.id, title: "test this please", tags: "html, ruby, js",
                     organization_id: org.id, with_main_image: false)
  end

  def generate_new_liquid(slug:)
    Liquid::Template.register_tag("link", LinkTag)
    Liquid::Template.parse("{% link #{slug} %}")
  end

  def generate_new_liquid_alias(slug:)
    Liquid::Template.register_tag("post", described_class)
    Liquid::Template.parse("{% post #{slug} %}")
  end

  def assert_link_tag_renders(rendered, article)
    expect(rendered).to include("ltag__link--embedded")
    expect(rendered).to include(CGI.escapeHTML(article.title))
    expect(rendered).to include(article.user.username)
  end

  def assert_org_link_tag_renders(rendered, article)
    expect(rendered).to include("ltag__link--embedded")
    expect(rendered).to include(CGI.escapeHTML(article.title))
    expect(rendered).to include(article.user.username)
  end

  it 'can use "post" as an alias' do
    liquid = generate_new_liquid_alias(slug: "/#{user.username}/#{article.slug}")
    assert_link_tag_renders(liquid.render, article)
  end

  it "does not raise an error when invalid" do
    expect { generate_new_liquid(slug: "fake_username/fake_article_slug") }
      .not_to raise_error
  end

  it "renders a proper link tag" do
    liquid = generate_new_liquid(slug: "#{user.username}/#{article.slug}")
    assert_link_tag_renders(liquid.render, article)
  end

  it "also tries to look for article by organization if failed to find by username" do
    liquid = generate_new_liquid(slug: "#{org_article.username}/#{org_article.slug}")
    assert_org_link_tag_renders(liquid.render, org_article)
  end

  it "renders with a leading slash" do
    liquid = generate_new_liquid(slug: "/#{user.username}/#{article.slug}")
    assert_link_tag_renders(liquid.render, article)
  end

  it "renders with a trailing slash" do
    liquid = generate_new_liquid(slug: "#{user.username}/#{article.slug}/")
    assert_link_tag_renders(liquid.render, article)
  end

  it "renders with both leading and trailing slashes" do
    liquid = generate_new_liquid(slug: "/#{user.username}/#{article.slug}/")
    assert_link_tag_renders(liquid.render, article)
  end

  it "renders with a full link" do
    liquid = generate_new_liquid(slug: "https://#{Settings::General.app_domain}/#{user.username}/#{article.slug}")
    assert_link_tag_renders(liquid.render, article)
  end

  it "raise error when url belongs to different domain" do
    expect do
      generate_new_liquid(slug: "https://xkcd.com#{article.path}")
    end.to raise_error(StandardError)
  end

  it "does not raise error if a subforem with domain exists" do
    create(:subforem, domain: "xkcd.com")
    expect do
      generate_new_liquid(slug: "https://Xkcd.com#{article.path}")
    end.not_to raise_error
  end

  it "renders with a full link with a trailing slash" do
    liquid = generate_new_liquid(slug: "https://#{Settings::General.app_domain}/#{user.username}/#{article.slug}/")
    assert_link_tag_renders(liquid.render, article)
  end

  it "renders with missing article" do
    article.delete
    liquid = generate_new_liquid(slug: "https://#{Settings::General.app_domain}/#{user.username}/#{article.slug}/")
    rendered = liquid.render
    expect(rendered).to include("Post not found or has been removed.")
    expect(rendered).to include("crayons-card")
  end

  it "renders with another subforem domain" do
    create(:subforem, domain: "xkcd.com")
    liquid = generate_new_liquid(slug: "https://xkcd.com/#{user.username}/#{article.slug}/")
    assert_link_tag_renders(liquid.render, article)
  end

  it "escapes title" do
    escaped_article = article.tap { |a| a.update_columns(title: "Hello & Hi <3 <script>") }
    liquid = generate_new_liquid(slug: "/#{user.username}/#{escaped_article.slug}/")
    assert_link_tag_renders(liquid.render, escaped_article)
  end

  context "when the article author is a community leader" do
    before do
      user.add_role(:community_leader_level_2)
      article.save!
      FeatureFlag.add(:community_favorites)
      FeatureFlag.enable(:community_favorites)
    end

    after do
      FeatureFlag.remove(:community_favorites)
    end

    it "renders the community leader icon" do
      liquid = generate_new_liquid(slug: "/#{user.username}/#{article.slug}")
      expect(liquid.render).to include(%(class="community-leader-icon"))
    end
  end

  context "when the article is not published" do
    it "renders the missing message for an unpublished user article" do
      draft = article.tap { |a| a.update_columns(title: "Draft User Article", published: false) }
      rendered = generate_new_liquid(slug: "#{user.username}/#{draft.slug}").render

      expect(rendered).to include("Post not found or has been removed.")
      expect(rendered).not_to include("Draft User Article")
    end

    it "renders the missing message for a scheduled user article" do
      scheduled = article.tap { |a| a.update_columns(title: "Scheduled Article", published_at: 2.days.from_now) }
      rendered = generate_new_liquid(slug: "#{user.username}/#{scheduled.slug}").render

      expect(rendered).to include("Post not found or has been removed.")
      expect(rendered).not_to include("Scheduled Article")
    end

    it "renders the missing message for an unpublished organization article" do
      org_draft = org_article.tap { |a| a.update_columns(title: "Draft Org Article", published: false) }
      rendered = generate_new_liquid(slug: "#{org.slug}/#{org_draft.slug}").render

      expect(rendered).to include("Post not found or has been removed.")
      expect(rendered).not_to include("Draft Org Article")
    end
  end
end
