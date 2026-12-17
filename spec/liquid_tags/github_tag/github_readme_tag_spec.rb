require "rails_helper"

RSpec.describe GithubTag::GithubReadmeTag, type: :liquid_tag, vcr: true do
  describe "#id" do
    let(:url_repository) { "https://github.com/rust-lang/rust" }
    let(:url_repository_fragment) { "https://github.com/rust-lang/rust#contributing" }
    let(:url_repository_not_found) { "https://github.com/abra/cadabra" }
    let(:url_repository_relative_links) { "https://github.com/nlepage/gophers" }
    let(:path_repository) { "rust-lang/rust" }
    let(:repo_owner) { "rust-lang" }
    let(:relative_link) { "<a href=\"https://github.com/nlepage/gophers#license\">License</a>" }

    def generate_tag(path, options = "")
      Liquid::Template.register_tag("github", GithubTag)
      Liquid::Template.parse("{% github #{path} #{options} %}")
    end

    it "rejects GitHub URL without domain" do
      expect do
        generate_tag("dsdsdsdsdssd3")
      end.to raise_error(StandardError)
    end

    it "rejects a blank github tag with the invalid input message" do
      expect do
        generate_tag("")
      end.to raise_error(StandardError, I18n.t("liquid_tags.github_tag.github_readme_tag.invalid_github_repository"))
    end

    it "rejects invalid GitHub repository URL" do
      expect do
        generate_tag("https://github.com/repository")
      end.to raise_error(StandardError)
    end

    it "rejects a non existing GitHub repository URL" do
      VCR.use_cassette("github_client_repository_not_found") do
        expect do
          generate_tag(url_repository_not_found)
        end.to raise_error(StandardError)
      end
    end

    it "renders a repository URL" do
      VCR.use_cassette("github_client_repository") do
        html = generate_tag(url_repository).render
        expect(html).to include(repo_owner)
      end
    end

    it "renders a repository path" do
      VCR.use_cassette("github_client_repository") do
        html = generate_tag(path_repository).render
        expect(html).to include(repo_owner)
      end
    end

    it "renders a repository URL with a trailing slash" do
      VCR.use_cassette("github_client_repository") do
        html = generate_tag("#{url_repository}/").render
        expect(html).to include(repo_owner)
      end
    end

    it "renders a repository path with a trailing slash" do
      VCR.use_cassette("github_client_repository") do
        html = generate_tag("#{path_repository}/").render
        expect(html).to include(repo_owner)
      end
    end

    it "renders a repository URL with a fragment" do
      VCR.use_cassette("github_client_repository") do
        html = generate_tag(url_repository_fragment).render
        expect(html).to include(repo_owner)
      end
    end

    it "renders a repository with a missing README" do
      github_client = Github::OauthClient.new(access_token: "token")
      allow(Github::OauthClient).to receive(:new).and_return(github_client)
      allow(github_client).to receive(:readme).and_raise(Github::Errors::NotFound)

      VCR.use_cassette("github_client_repository") do
        template = generate_tag(url_repository).render
        readme_class = "ltag-github-body"
        expect(template).not_to include(readme_class)
      end
    end

    it "renders a repository with relative links in README" do
      VCR.use_cassette("github_client_repository_relative_links") do
        html = generate_tag(url_repository_relative_links).render
        expect(html).to include(relative_link)
      end
    end

    describe "options" do
      it "rejects invalid options" do
        expect do
          generate_tag(url_repository, "acme").render
        end.to raise_error(StandardError)
      end

      it "accepts 'no-readme' as an option" do
        VCR.use_cassette("github_client_repository_no_readme") do
          template = generate_tag(url_repository, "no-readme").render
          readme_css_class = "ltag-github-body"
          expect(template).not_to include(readme_css_class)
        end
      end
    end

    describe "regressions" do
      it "parses a repository with invalid img tags" do
        VCR.use_cassette("github_client_repository_invalid_img_tag") do
          # this particular repository contains the tag `<img style="max-width:100%;">`
          # which shouldn't fail rendering
          html = generate_tag("sirixdb/sirix").render
          expect(html).to include("sirix")
        end
      end

      it "correctly handles different types of relative paths in README" do
        tag = described_class.new("https://github.com/owner/repo")
        readme_html = <<~HTML
          <a href="#license">Anchor</a>
          <a href="blob/main/file.png">Relative</a>
          <a href="/owner/repo/blob/main/file.png">Absolute</a>
          <img src="image.png">
          <a href="https://external.com">External</a>
        HTML

        result = tag.send(:clean_relative_path!, readme_html, "https://github.com/owner/repo")

        expect(result).to include('href="https://github.com/owner/repo#license"')
        expect(result).to include('href="https://github.com/owner/repo/blob/main/file.png"')
        expect(result).not_to include("/owner/repo/owner/repo/") # Should not duplicate path
        expect(result).to include('src="https://raw.githubusercontent.com/owner/repo/HEAD/image.png"')
        expect(result).to include('href="https://external.com"')
      end
    end

    describe "relative img src rewriting" do
      let(:tag) { described_class.new("https://github.com/owner/repo") }
      let(:repo_url) { "https://github.com/owner/repo" }

      it "rewrites a relative img src to a raw.githubusercontent.com URL" do
        html = '<img src="docs/screenshot.png">'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('src="https://raw.githubusercontent.com/owner/repo/HEAD/docs/screenshot.png"')
      end

      it "does not rewrite an absolute img src" do
        html = '<img src="https://cdn.example.com/logo.png">'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('src="https://cdn.example.com/logo.png"')
        expect(result).not_to include("raw.githubusercontent.com")
      end

      it "does not rewrite a root-relative img src to raw.githubusercontent.com" do
        # Root-relative paths (starting with /) go through the base_github_url branch, not raw
        html = '<img src="/owner/repo/raw/main/logo.png">'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('src="https://github.com/owner/repo/raw/main/logo.png"')
        expect(result).not_to include("raw.githubusercontent.com")
      end

      it "does not rewrite a relative a href to raw.githubusercontent.com" do
        html = '<a href="blob/main/README.md">README</a>'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('href="https://github.com/owner/repo/blob/main/README.md"')
        expect(result).not_to include("raw.githubusercontent.com")
      end

      it "does not rewrite an img with a blank src to a bogus raw.githubusercontent.com URL" do
        html = '<img src="">'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).not_to include("raw.githubusercontent.com")
        expect(result).not_to include("/HEAD/")
      end

      it "does not rewrite an img with no src attribute to a bogus raw.githubusercontent.com URL" do
        html = "<img>"
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).not_to include("raw.githubusercontent.com")
        expect(result).not_to include("/HEAD/")
      end

      it "does not rewrite a protocol-relative img src (//cdn.example.com/img.png)" do
        html = '<img src="//cdn.example.com/img.png">'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('src="//cdn.example.com/img.png"')
        expect(result).not_to include("raw.githubusercontent.com")
        expect(result).not_to include("/HEAD/")
      end

      it "does not rewrite a data: URI img src" do
        html = '<img src="data:image/png;base64,abc123">'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('src="data:image/png;base64,abc123"')
        expect(result).not_to include("raw.githubusercontent.com")
        expect(result).not_to include("/HEAD/")
      end

      it "does not rewrite a mailto: href to a github path" do
        html = '<a href="mailto:user@example.com">Email</a>'
        result = tag.send(:clean_relative_path!, html, repo_url)
        expect(result).to include('href="mailto:user@example.com"')
        expect(result).not_to include("github.com/owner/repo/mailto")
      end
    end
  end
end
