require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Organization related tags in settings" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :org_admin, :without_profile, profile_image: nil)
  end
  let_it_be(:organization, refind: true) { user.organizations.first }

  before { sign_in user }

  def make_pro
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
  end

  def save_tags(names)
    patch "/#{organization.slug}/settings", params: { organization: { related_tag_names: names } }
  end

  it "lets a Pro organization's admins pick related tags", :aggregate_failures do
    make_pro
    get "/#{organization.slug}/settings"
    expect(response.body).to include("organization_related_tag_names")

    save_tags("#Observability, tracing")
    expect(organization.reload.related_tag_names).to eq(%w[observability tracing])

    save_tags(nil)
    expect(organization.reload.related_tag_names).to be_empty
  end

  it "limits a Pro organization's admins to #{Organization::PRO_RELATED_TAG_NAMES_MAX} tags" do
    make_pro
    save_tags("one, two, three, four")

    expect(organization.reload.related_tag_names).to be_empty
    expect(response.body).to include("can have at most 3 tags")
  end

  it "keeps saved tags when a submitted tag has no valid name", :aggregate_failures do
    make_pro
    organization.update!(related_tag_names: ["tracing"])

    ["#", "<bad>", "ruby, #", ",,,"].each do |input|
      save_tags(input)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("#organization_related_tag_names")["value"]).to eq(input)
      expect(organization.reload.related_tag_names).to eq(["tracing"])
    end
  end

  it "rejects non-string JSON tags without overwriting the saved list", :aggregate_failures do
    make_pro
    organization.update!(related_tag_names: ["tracing"])

    [false, 42].each do |value|
      patch "/#{organization.slug}/settings", params: { organization: { related_tag_names: value } }, as: :json
      expect(response).to have_http_status(:bad_request)
      expect(organization.reload.related_tag_names).to eq(["tracing"])
    end
  end

  it "rejects oversized tag fields before looking up aliases", :aggregate_failures do
    make_pro
    organization.update!(related_tag_names: ["tracing"])
    allow(Tag).to receive(:find_preferred_aliases_for).and_call_original

    save_tags("ruby " * 6000)

    expect(response).to have_http_status(:bad_request)
    expect(organization.reload.related_tag_names).to eq(["tracing"])
    expect(Tag).not_to have_received(:find_preferred_aliases_for)
  end

  it "looks up each normalized tag once before resolving aliases", :aggregate_failures do
    make_pro
    allow(Tag).to receive(:find_preferred_aliases_for).and_call_original

    save_tags("#Ruby ruby RUBY, " * 40)

    expect(Tag).to have_received(:find_preferred_aliases_for).with(["ruby"]).once
    expect(organization.reload.related_tag_names).to eq(["ruby"])
  end

  it "keeps a longer list a site admin set while the organization edits other fields" do
    make_pro
    organization.update!(related_tag_names: %w[one two three four five])
    patch "/#{organization.slug}/settings", params: { organization: { text_color_hex: "#111111" } }

    expect(organization.reload).to have_attributes(text_color_hex: "#111111",
                                                   related_tag_names: %w[one two three four five])
  end

  it "ignores related tags from organizations that aren't Pro", :aggregate_failures do
    get "/#{organization.slug}/settings"
    expect(response.body).not_to include("organization_related_tag_names")

    save_tags("observability")
    expect(organization.reload.related_tag_names).to be_empty
  end

  context "with a form opened before a site admin changed the tags" do
    before do
      make_pro
      organization.update!(related_tag_names: %w[one two three four five])
    end

    def save_form(names, shown: "")
      patch "/#{organization.slug}/settings",
            params: { organization: { summary: "Updated", related_tag_names: names, related_tag_names_shown: shown } }
    end

    it "keeps the admin's tags when the tag field is untouched", :aggregate_failures do
      save_form("")

      expect(organization.reload).to have_attributes(summary: "Updated", related_tag_names: %w[one two three four five])
    end

    it "still lets the organization clear the tags deliberately" do
      save_form("", shown: "one, two, three, four, five")

      expect(organization.reload.related_tag_names).to be_empty
    end
  end

  it "resolves tag aliases to the preferred name, which posts carry", :aggregate_failures do
    make_pro
    create(:tag, name: "javascript")
    create(:tag, name: "js", alias_for: "javascript")
    save_tags("js, javascript, tracing")

    expect(organization.reload.related_tag_names).to eq(%w[javascript tracing])

    FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
    article = create(:published_article, user: user, tag_list: "javascript")
    expect(Billboards::RelatedCardSelector.call(article: article.decorate))
      .to have_attributes(organization: organization)
  end

  it "follows an alias chain to the name posts carry" do
    make_pro
    create(:tag, name: "ruby")
    create(:tag, name: "rails", alias_for: "ruby")
    create(:tag, name: "ror", alias_for: "rails")
    save_tags("ror")

    expect(organization.reload.related_tag_names).to eq(["ruby"])

    FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
    article = create(:article, user: user, tags: "ror", with_main_image: false).reload
    expect(Billboards::RelatedCardSelector.call(article: article.decorate))
      .to have_attributes(organization: organization)
  end
end
