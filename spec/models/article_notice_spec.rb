require "rails_helper"

RSpec.describe ArticleNotice do
  let(:article) { create(:article) }
  let(:notice) { article.build_site_notice(message: "This guide covers version one.", placement: "body") }

  it "accepts a notice without a link or with an HTTPS link" do
    expect(notice).to be_valid
    notice.link_url = "https://example.org/migrate"
    expect(notice).to be_valid
  end

  it "rejects unsupported placements, unsafe link schemes and overlong messages", :aggregate_failures do
    notice.assign_attributes(placement: "feed", link_url: "javascript:alert(1)", message: "x" * 301)
    expect(notice).not_to be_valid
    expect(notice.errors.attribute_names).to include(:placement, :link_url, :message)
  end

  it "does not allow a second site notice for the same post" do
    notice.save!
    expect(notice.dup).not_to be_valid
  end

  it "purges the reader page after adding, moving, and removing the notice" do
    key = article.record_key
    paths = [article.path, "#{article.path}/comments"]
    allow(EdgeCache::PurgeByKey).to receive(:call).and_call_original
    notice.save!
    notice.update!(placement: "discussion")
    notice.destroy!
    expect(EdgeCache::PurgeByKey).to have_received(:call).with(key, fallback_paths: paths).exactly(3).times
  end
end
