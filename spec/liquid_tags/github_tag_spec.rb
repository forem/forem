require "rails_helper"

RSpec.describe GithubTag, type: :liquid_tag do
  def generate_tag(input)
    Liquid::Template.register_tag("github", described_class)
    Liquid::Template.parse("{% github #{input} %}")
  end

  describe "choosing between the issue and the readme embed" do
    let(:readme_tag) { instance_double(GithubTag::GithubReadmeTag, render: "readme embed") }

    before do
      allow(GithubTag::GithubReadmeTag).to receive(:new).and_return(readme_tag)
      allow(GithubTag::GithubIssueTag).to receive(:new)
    end

    it "treats a repository whose name contains 'pull' as a repository" do
      template = generate_tag("https://github.com/raphlinus/pulldown-cmark")

      expect(template.render).to eq("readme embed")
      expect(GithubTag::GithubReadmeTag).to have_received(:new).with("https://github.com/raphlinus/pulldown-cmark")
      expect(GithubTag::GithubIssueTag).not_to have_received(:new)
    end

    it "treats a repository whose name contains 'issues' as a repository" do
      template = generate_tag("https://github.com/acme/open-issues no-readme")

      expect(template.render).to eq("readme embed")
      expect(GithubTag::GithubIssueTag).not_to have_received(:new)
    end

    it "treats an owner whose name contains 'pull' as an owner" do
      template = generate_tag("https://github.com/pullapprove/reviewable")

      expect(template.render).to eq("readme embed")
      expect(GithubTag::GithubIssueTag).not_to have_received(:new)
    end

    it "still sends issue and pull request links to the issue embed" do
      issue_tag = instance_double(GithubTag::GithubIssueTag, render: "issue embed")
      allow(GithubTag::GithubIssueTag).to receive(:new).and_return(issue_tag)

      urls = %w[
        https://github.com/rails/rails/issues/1
        https://github.com/rails/rails/pull/2
        https://github.com/rails/rails/pull/2#issuecomment-3
      ]
      urls.each do |url|
        expect(generate_tag(url).render).to eq("issue embed")
      end
      expect(GithubTag::GithubReadmeTag).not_to have_received(:new)
    end
  end
end
