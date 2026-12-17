require "rails_helper"

RSpec.describe MarkdownProcessor::Parser, type: :service do
  let(:random_word) { Faker::Lorem.word }
  let(:basic_parsed_markdown) { described_class.new(random_word) }

  def generate_and_parse_markdown(raw_markdown)
    described_class.new(raw_markdown).finalize
  end

  it "renders complex markdown content without Liquid syntax errors" do
    markdown_content = <<~MARKDOWN
      GitHub Copilot, the AI-powered coding assistant, has recently introduced [Copilot Extensions](https://github.com/features/copilot/extensions) to enhance its ecosystem. This feature, now in [public beta](https://github.blog/news-insights/product-news/enhancing-the-github-copilot-ecosystem-with-copilot-extensions-now-in-public-beta/), allows developers to create custom extensions that integrate with Copilot. In this blog post, we'll walk through the process of creating your first GitHub Copilot extension.
  
      Before we begin, it's important to note that you need to have an active GitHub Copilot subscription to create and use Copilot extensions.
  
      ## Creating the Endpoint for Your Copilot Extension
  
      A Copilot extension is essentially a GitHub app with a specific endpoint. Let's set up the project and create this endpoint, which together will form your Copilot extension.
  
      ### Setting Up Your Project
  
      In this guide, we're using [Hono.js](https://hono.dev/) as our web framework, but you can use any web framework or web server of your choice. The core concepts will remain the same regardless of the framework you choose. The only thing to be aware of about the SDK is, for the moment, the only languages supported are TypeScript and JavaScript.
  
      1. Create a new Hono project using the Hono CLI:
  
          ```bash
          npm create hono@latest
          ```
  
          Follow the prompts to set up your project. This will create a new TypeScript project using [Hono.js](https://hono.dev/), a lightweight and fast web framework.
  
      2. Install the preview SDK for Copilot extensions and Octokit's core package:
  
          ```bash
          npm install @copilot-extensions/preview-sdk @octokit/core
          ```
    MARKDOWN
  
    # Ensure that rendering does not raise any errors
    expect { generate_and_parse_markdown(markdown_content) }.not_to raise_error
  
    # Generate the HTML output
    output = generate_and_parse_markdown(markdown_content)
  
    # Check that the output does not contain any Liquid syntax errors
    expect(output).not_to include("Liquid syntax error: Unknown tag")
  
    # Optionally, you can check if the output contains expected HTML elements
    expect(output).to include('<pre class="highlight shell"><code>npm create hono@latest
</code></pre>')
  end

  it "renders plain text as-is" do
    expect(basic_parsed_markdown.finalize).to include(random_word)
  end

  it "escapes liquid tags in codeblock" do
    code_block = "```\n{% what %}\n```"
    expect(generate_and_parse_markdown(code_block)).to include("{% what %}")
  end

  it "escapes the `raw` Liquid tag in codeblocks" do
    code_block = "```\n{% raw %}some text{% endraw %}\n```"
    expect(generate_and_parse_markdown(code_block)).to include("{% raw %}", "{% endraw %}")
  end

  it "does not allow button tag" do
    button = "<button>no</button>"
    expect(generate_and_parse_markdown(button)).not_to include("button")
  end

  it "does not render the escaped dashes when using a `raw` Liquid tag in codeblocks with syntax highlighting" do
    code_block = "```js\n{% raw %}some text{% endraw %}\n```"
    expect(generate_and_parse_markdown(code_block)).not_to include("----")
  end

  it "escapes some triple backticks within a codeblock when using tildes" do
    code_block = "~~~\nhello\n// ```\nwhatever\n// ```\n~~~"
    number_of_triple_backticks = generate_and_parse_markdown(code_block).scan("```").count
    expect(number_of_triple_backticks).to eq(2)
  end

  xit "allows more than 1 codeblock written separately" do
    code_block = "~~~\n Hello my name is  \n~~~   \n ```\n whatever too \n```"
    number_of_code_blocks = generate_and_parse_markdown(code_block).scan("<code>").count
    expect(number_of_code_blocks).to eq(2)
  end

  it "does not throw an error if code in codeblock does not match language" do
    code_block = "```javascript\n print(123) \n```"
    generated_code_block = generate_and_parse_markdown(code_block)
    expect(generated_code_block).to include("print", "123")
  end

  it "does not remove the non-'raw tag related' four dashes" do
    code_block = "```\n----\n```"
    expect(generate_and_parse_markdown(code_block)).to include("----")
  end

  it "renders deeply nested lists without dropping text" do
    # Redcarpet drops text at nesting levels >= 5 (16+ spaces)
    # 17 spaces + marker + text
    markdown = "                 * Deeply nested list item"
    output = generate_and_parse_markdown(markdown)
    expect(output).to include("Deeply nested list item")
  end

  it "does not rewrite list-shaped lines inside fenced code blocks" do
    markdown = <<~MARKDOWN
      ```
                   * This should remain untouched
      ```
    MARKDOWN
    output = generate_and_parse_markdown(markdown)
    expect(output).to include("             * This should remain untouched")
  end

  it "does not merge following line when list marker has no trailing text" do
    markdown = <<~MARKDOWN
                   * 
    Next line
    MARKDOWN
    output = generate_and_parse_markdown(markdown)
    expect(output).to include("Next line")
    expect(output).not_to include(" * Next line")
  end



  it "correctly renders escaped code blocks with more than 3 backticks" do
    # This is the reproduction case from issue #17991
    # Input: ```` ```javascript ````
    # Expected: The inner ```javascript should be rendered as literal text
    markdown_content = "````\n```javascript\n````"
    output = generate_and_parse_markdown(markdown_content)
    
    expect(output).to include("```javascript")
    expect(output).not_to include("Liquid syntax error")
  end

  it "escapes the `raw` Liquid tag in codespans" do
    code_block = "``{% raw %}some text{% endraw %}``"
    expect(generate_and_parse_markdown(code_block)).to include("{% raw %}", "{% endraw %}")
  end

  it "escapes the `raw` Liquid tag in inline code" do
    code_block = "`{% raw %}some text{% endraw %}`"
    expect(generate_and_parse_markdown(code_block)).to include("{% raw %}", "{% endraw %}")
  end

  it "escapes codeblocks in numbered lists" do
    code_block = <<~CODE_BLOCK
      1. Define your hooks in config file `lefthook.yml`

        ```yaml
         pre-push:
            parallel: true
            commands:
            rubocop:
         run: bundle exec rspec --fail-fast

        ```
    CODE_BLOCK

    escaped_codeblock = generate_and_parse_markdown(code_block)
    expect(escaped_codeblock).not_to include("```")
    expect(escaped_codeblock).not_to include("`")
    expect(escaped_codeblock).to include("bundle exec rspec --fail-fast")
  end

  it "escapes liquid tags in code spans" do
    code_span = "``{% what %}``"
    expect(generate_and_parse_markdown(code_span)).to include("{% what %}")
  end

  it "renders double backtick code spans properly" do
    code_span = "``#{random_word}``"
    expect(generate_and_parse_markdown(code_span)).to include random_word
  end

  it "does not let a stray backtick swallow the fenced code block after it" do
    markdown = <<~MARKDOWN
      - `v` is `"ZZZ". It is **the value** of the cursor.

      Some text in between.

      ```go
      func main() {
        fmt.Println("{{ hello }}")
      }
      ```
    MARKDOWN

    html = generate_and_parse_markdown(markdown)

    expect(html).to include("<code>v</code>")
    expect(html).to include("<strong>the value</strong>")
    expect(html.scan("<pre").size).to eq(1)
    expect(html).to include("fmt")
    expect(html).to include("{{ hello }}")
    expect(html).not_to include("```")
  end

  it "still renders an inline code span that wraps onto the next line" do
    html = generate_and_parse_markdown("a `b\nc` d")

    expect(html).to match(%r{<code>b<br>\nc</code>})
  end

  it "does not let a stray backtick swallow a fenced code block immediately after it without a blank line" do
    markdown = <<~MARKDOWN
      Here is a stray ` backtick before a heading
      ## Decode
      ```go
      func main() {
        fmt.Println("{{ hello }}")
      }
      ```
    MARKDOWN

    html = generate_and_parse_markdown(markdown)

    expect(html).to include("Decode")
    expect(html.scan("<pre").size).to eq(1)
    expect(html).to include("fmt")
    expect(html).to include("{{ hello }}")
    expect(html).not_to include("```")
  end

  it "does not let a stray backtick in a blockquote cross a blockquote blank line or swallow a quoted fence" do
    markdown = <<~MARKDOWN
      > - `v` is `"ZZZ". It is **bold**.
      >
      > ```go
      > func main() { fmt.Println("{{ hello }}") }
      > ```
    MARKDOWN

    html = generate_and_parse_markdown(markdown)

    expect(html).to include("<code>v</code>")
    expect(html).to include("<strong>bold</strong>")
    expect(html.scan("<pre").size).to eq(1)
    expect(html).to include("{{ hello }}")
    expect(html).not_to include("```")

    multiline_blockquote = "> a `b\n> c` d\n"
    expect(generate_and_parse_markdown(multiline_blockquote)).to match(%r{<code>b<br>\nc</code>})
  end

  it "does not let a stray backtick cross CR-only blank lines into a fenced code block" do
    markdown = "a ` b\r\r```go\rfunc main() {}\r```\r"

    html = generate_and_parse_markdown(markdown)

    expect(html.scan("<pre").size).to eq(1)
    expect(html).to include("main")
    expect(html).not_to include("```")
  end

  it "wraps figcaptions with figures" do
    code_span = "<p>Statement</p>\n<figcaption>A fig</figcaption>"
    test = generate_and_parse_markdown("<p>case: </p>#{code_span}")
    expect(test).to eq("<p>case: </p>\n<figure>#{code_span}</figure>\n\n\n\n")
  end

  it "does not wrap figcaptions already in figures" do
    code_span = "<figure><p>Statement</p>\n<figcaption>A fig</figcaption></figure>"
    test = generate_and_parse_markdown(code_span)
    expect(test).to eq("#{code_span}\n\n\n\n")
  end

  it "does not wrap figcaptions without predecessors" do
    code_span = "<figcaption>A fig</figcaption>"
    test = generate_and_parse_markdown(code_span)
    expect(test).to eq("#{code_span}\n\n")
  end

  it "converts code tag to triple backticks" do
    content = "<code>\n this is some random code \n</code>"
    code_block_object = described_class.new(content)
    test = code_block_object.convert_code_tags_to_triple_backticks(content)
    expect(test).not_to include("<code>")
    expect(test).not_to include("</code>")
    expect(test).to include("```")
  end

  it "converts multiple code tags to triple backticks" do
    content = "<code>\n this is some random code \n</code>\n\n<code>\n more random code \n</code>"
    code_block_object = described_class.new(content)
    test = code_block_object.convert_code_tags_to_triple_backticks(content)
    expect(test).not_to include("<code>")
    expect(test).not_to include("</code>")
    expect(test).to include("```")
  end

  it "ignores code tag if pre tag is present" do
    content = "<pre>\n<code>\n this is some random code \n</code>\n</pre>"
    code_block_object = described_class.new(content)
    test = code_block_object.convert_code_tags_to_triple_backticks(content)
    expect(test).to include("<pre>\n<code>")
    expect(test).to include("</code>\n</pre>")
    expect(test).not_to include("```")
  end

  it "ignores code tag if tags are inline" do
    content = "<code> this is some random code </code>"
    code_block_object = described_class.new(content)
    test = code_block_object.convert_code_tags_to_triple_backticks(content)
    expect(test).to include("<code>")
    expect(test).to include("</code>")
    expect(test).not_to include("```")
  end

  it "returns original content if code tag is not present" do
    content = "this is some random code"
    code_block_object = described_class.new(content)
    test = code_block_object.convert_code_tags_to_triple_backticks(content)
    expect(test).to be(content)
  end

  it "permits abbr tags" do
    result = generate_and_parse_markdown("<abbr title=\"ol korrect\">OK</abbr>")
    expect(result).to include("<abbr title=\"ol korrect\">OK</abbr>")
  end

  context "when rendering links markdown" do
    # the following specs are testing HTMLRouge
    it "renders properly if protocol http is included" do
      code_span = "[github](http://github.com)"
      test = generate_and_parse_markdown(code_span)
      expect(test)
        .to eq("<p><a href=\"http://github.com\" target=\"_blank\" rel=\"noopener noreferrer\">github</a></p>\n\n")
    end

    it "renders properly if protocol https is included" do
      code_span = "[github](https://github.com)"
      test = generate_and_parse_markdown(code_span)
      expect(test)
        .to eq("<p><a href=\"https://github.com\" target=\"_blank\" rel=\"noopener noreferrer\">github</a></p>\n\n")
    end

    it "renders properly if protocol is not included" do
      code_span = "[github](github.com)"
      test = generate_and_parse_markdown(code_span)
      expect(test).to eq("<p><a href=\"//github.com\">github</a></p>\n\n")
    end

    it "renders properly relative paths" do
      code_span = "[career tag](/t/career)"
      test = generate_and_parse_markdown(code_span)
      app_protocol = ApplicationConfig["APP_PROTOCOL"]
      app_domain = ApplicationConfig["APP_DOMAIN"]
      expect(test).to eq("<p><a href=\"#{app_protocol}#{app_domain}/t/career\">career tag</a></p>\n\n")
    end

    it "renders properly anchored links" do
      code_span = "[Chapter 1](#chapter-1)"
      test = generate_and_parse_markdown(code_span)
      expect(test).to eq("<p><a href=\"#chapter-1\">Chapter 1</a></p>\n\n")
    end

    it "renders mailto links correctly" do
      code_span = "[Contact us](mailto:test@example.com)"
      test = generate_and_parse_markdown(code_span)
      expect(test).to eq("<p><a href=\"mailto:test@example.com\">Contact us</a></p>\n\n")
    end


    it "preserves hyperlinks and structure in five-level nested lists" do
      nested_list = <<~MARKDOWN
        - The [first](https://dev.to/) list:
            - The [second](https://dev.to/) list:
                - The [third](https://dev.to/) list:
                    - The [fourth](https://dev.to/) list:
                        - The [fifth](https://dev.to/) list:
      MARKDOWN

      test = generate_and_parse_markdown(nested_list)
      doc = Nokogiri::HTML.fragment(test)

      links = doc.css('a[href="https://dev.to/"]')
      expect(links.size).to eq(5)

      links.each do |link|
        expect(link["target"]).to eq("_blank")
        rel_values = link["rel"].to_s.split
        expect(rel_values).to include("noopener", "noreferrer")
      end

      expect(links.map(&:text)).to match_array(%w[first second third fourth fifth])

      expect(doc.css("ul").size).to eq(5)

      # Ensure at least one link is nested within five levels of <ul>
      expect(
        links.any? { |link| link.ancestors("ul").size == 5 }
      ).to be(true)
    end

    it "renders ten-level nested lists without dropping the deeply nested item text" do
      # Redcarpet drops link text once list nesting reaches level 5 (16+ spaces
      # of indentation). Parser#finalize works around this by rewriting the
      # markdown links on those deeply nested lines into raw <a> HTML. This
      # fixture builds a genuine ten-level list WITH its parent items, so the
      # whole tree renders as list elements rather than an indented code block.
      labels = %w[one two three four five six seven eight nine ten]
      nested_list = labels.each_with_index.map do |label, index|
        indent = " " * (index * 4)
        "#{indent}- The [#{label}](https://dev.to/) list:"
      end.join("\n")

      test = generate_and_parse_markdown("#{nested_list}\n")
      doc = Nokogiri::HTML.fragment(test)

      # No deeply nested line should have been swallowed into a code block.
      expect(doc.css("pre")).to be_empty

      links = doc.css('a[href="https://dev.to/"]')

      # All ten link texts must survive, including the deeper-than-fifth entries
      # that are flattened by the normalization step.
      expect(links.map(&:text)).to match_array(labels)

      # Every item renders as a list element (either a true <li>, or, for the
      # flattened deep levels, inside the list structure rather than a code block).
      expect(doc.css("li").size).to be >= 5
      expect(doc.css("ul, ol").size).to be >= 5

      # The levels deeper than five are the ones the disconnected helper fails to
      # cover: assert their text specifically survived the finalize pipeline.
      %w[six seven eight nine ten].each do |deep_label|
        expect(links.map(&:text)).to include(deep_label)
      end
    end

    it "preserves indentation beyond the nested-list cutoff inside fenced code blocks" do
      # The deeply-nested-list workaround targets lines indented 16+ spaces.
      # Content inside fenced code blocks must be left untouched even when it is
      # indented past that cutoff. We build the fixture without a squiggly
      # heredoc (`<<~`) on purpose: `<<~` strips common leading whitespace, which
      # would dedent the body below 16 spaces and hide any regression that
      # truncates indentation above the cutoff.
      deep_indent = " " * 20
      markdown = "```\n#{deep_indent}deeply indented code line\n```\n"

      output = generate_and_parse_markdown(markdown)
      code = Nokogiri::HTML.fragment(output).at_css("pre code")

      expect(code).to be_present
      # The full 20-space indentation must survive verbatim.
      expect(code.text).to include("#{deep_indent}deeply indented code line")
      # The markdown link normalization must not have rewritten anything here.
      expect(output).not_to include("<a href")
    end

    it "renders tel links correctly" do
      code_span = "[Call us](tel:+1234567890)"
      test = generate_and_parse_markdown(code_span)
      expect(test).to eq("<p><a href=\"tel:+1234567890\">Call us</a></p>\n\n")
    end

    it "renders other protocol links correctly" do
      code_span = "[FTP Server](ftp://files.example.com)"
      test = generate_and_parse_markdown(code_span)
      expect(test).to eq("<p><a href=\"ftp://files.example.com\">FTP Server</a></p>\n\n")
    end

    it "does not render CSS classes" do
      expect(generate_and_parse_markdown("<center class=\"w-100\"></center>"))
        .to exclude("class")
        .and exclude("w-100")
    end
  end

  describe "image URL processing" do
    let(:original_url) { "https://example.com/image.jpg" }
    let(:modified_url) { "https://modified.com/image.jpg" }

    before do
      allow(MediaStore).to receive(:find_by).with(original_url: original_url)
        .and_return(double(output_url: modified_url)) # rubocop:disable RSpec/VerifiedDoubles
    end

    it "replaces the image URL in the HTML but not in the Markdown" do
      markdown = "![alt text](#{original_url})"
      rendered_html = generate_and_parse_markdown(markdown)

      expect(rendered_html).to include(modified_url)
      expect(rendered_html).not_to include(original_url)
      expect(markdown).to include(original_url)
    end

    it "replaces the image if the markdown is a nested <img> within a markdown link that has alt and title" do
      markdown = "[<img src='#{original_url}' alt='test' title='test' />](https://random-other-url.com)"
      rendered_html = generate_and_parse_markdown(markdown)

      expect(rendered_html).to include(modified_url)
      expect(rendered_html).to include('alt="test"')
      expect(rendered_html).not_to include(original_url)
    end

    it "replaces the image if the markdown is a nested <img> within a markdown link that has alt and no title" do
      markdown = "[<img src='#{original_url}' alt='test' />](https://random-other-url.com)"
      rendered_html = generate_and_parse_markdown(markdown)

      expect(rendered_html).to include(modified_url)
      expect(rendered_html).to include('alt="test"')
      expect(rendered_html).not_to include(original_url)
    end

    it "replaces the image if the markdown is a nested <img> within a markdown link that has no alt or title" do
      markdown = "[<img src='#{original_url}' />](https://random-other-url.com)"
      rendered_html = generate_and_parse_markdown(markdown)

      expect(rendered_html).to include(modified_url)
      expect(rendered_html).not_to include(original_url)
    end

    it "does not replace image if malformed <img" do
      markdown = "[<img src='#{original_url}](https://random-other-url.com)"
      rendered_html = generate_and_parse_markdown(markdown)

      p rendered_html
      expect(rendered_html).not_to include(modified_url)
    end

    it "falls back to the original URL if no modified URL is found" do
      allow(MediaStore).to receive(:find_by).with(original_url: original_url)
        .and_return(nil)
      markdown = "![alt text](#{original_url})"
      rendered_html = generate_and_parse_markdown(markdown)

      expect(rendered_html).to include(original_url)
    end
  end

  describe "mentions" do
    let(:user) { build_stubbed(:user) }

    before { allow(User).to receive(:find_by).with(username: user.username).and_return(user) }

    it "works normally" do
      mention = "@#{user.username}"
      result = generate_and_parse_markdown(mention)
      expect(result).to include "<a"
    end

    it "works with underscore" do
      mention = "what was found here _@#{user.username}_ let see"
      result = generate_and_parse_markdown(mention)
      expect(result).to include "<a", "<em"
    end

    it "works in ul/li tag" do
      mention = <<~DOC
        `@#{user.username}` one two, @#{user.username} three four:
          - `@#{user.username}`
      DOC
      result = generate_and_parse_markdown(mention)

      # rubocop:disable Layout/LineLength
      expected_result = "<p><code>@#{user.username}</code> one two, <a class=\"mentioned-user\" " \
                        "href=\"#{ApplicationConfig['APP_PROTOCOL']}#{ApplicationConfig['APP_DOMAIN']}/#{user.username}\">" \
                        "@#{user.username}</a> three four:</p>\n\n<ul>\n<li><code>@#{user.username}</code></li>\n</ul>\n\n"
      # rubocop:enable Layout/LineLength
      expect(result).to eq(expected_result)
    end

    it "does not work in code tag" do
      mention = "this is a chunk of text `@#{user.username}`"
      result = generate_and_parse_markdown(mention)
      expect(result).to include "<code"
      expect(result).not_to include "<a"
    end

    it "works with markdown heavy contents" do
      mention = "test **[link?](https://dev.to/ben/)** thread, @#{user.username} talks :"
      result = generate_and_parse_markdown(mention)
      expect(result).to include "<a class=\"mentioned-user\""
    end
  end

  it "renders a double backtick codespan with a word wrapped in single backticks properly" do
    code_span = "`` `#{random_word}` ``"
    expect(generate_and_parse_markdown(code_span)).to include "`#{random_word}`"
  end

  it "escapes liquid tags in inline code" do
    inline_code = "`{% what %}`"
    expect(generate_and_parse_markdown(inline_code)).to include(inline_code[1..-2])
  end

  context "when checking XSS attempt in markdown content" do
    it "raises an error if XSS attempt detected" do
      expect do
        generate_and_parse_markdown("src='DatA:text/html;base64:xxxx'")
      end.to raise_error(ArgumentError)

      expect do
        generate_and_parse_markdown("src=\"&\"")
      end.to raise_error(ArgumentError)
    end

    it "does not raise error if no XSS attempt detected" do
      expect do
        generate_and_parse_markdown("```const data = 'data:text/html';```")
      end.not_to raise_error
    end

    it "does not raise error if XSS is inside tripe backticks code blocks" do
      code_block = "```\n src='data \n```"

      expect { generate_and_parse_markdown(code_block) }.not_to raise_error
    end

    it "does not raise error if XSS is inside double backticks code blocks" do
      code_block = "`` src='data ``"

      expect { generate_and_parse_markdown(code_block) }.not_to raise_error
    end

    it "does not raise error if XSS is inside single backtick code blocks" do
      code_block = "` src='data `"

      expect { generate_and_parse_markdown(code_block) }.not_to raise_error
    end

    it "does not raise error if XSS is inside triple tildes code blocks" do
      code_block = "~~~\n src='data \n~~~"

      expect { generate_and_parse_markdown(code_block) }.not_to raise_error
    end

    it "raises and error if XSS attempt is in between codeblocks" do
      markdown = <<~MARKDOWN
        ```
          code block 1
        ```

        src='data

        ```
          code block 2
        ```
      MARKDOWN

      expect { generate_and_parse_markdown(markdown) }.to raise_error(ArgumentError)
    end
  end

  context "when provided with an @username" do
    context "when html has injected styles" do
      before do
        create(:user, username: "User1")
      end

      let(:suspicious) do
        <<~HTML.strip
          <style>x{animation:s}@User1 s{}
          <style>{transition:color 1s}:hover{color:red}
        HTML
      end

      it "strips the styles as expected" do
        linked_user = %(<a class="mentioned-user" href="#{ApplicationConfig['APP_PROTOCOL']}forem.test/user1">@user1</a>)
        expected_result = <<~HTML.strip
          <p>x{animation:s}#{linked_user} s{}&lt;br&gt;
          &lt;style&gt;{transition:color 1s}:hover{color:red}&lt;/p&gt;
          </p>
        HTML
        parsed = generate_and_parse_markdown(suspicious)
        expect(parsed.strip).to eq(expected_result)
      end
    end

    it "links to a user if user exist" do
      username = create(:user).username
      with_user = "@#{username}"
      html = Nokogiri::HTML(generate_and_parse_markdown(with_user))
      expect(html.search("a").to_s).to include("/#{username}")
    end

    it "doesn't link to a user if user doesn't exist" do
      with_user = "@#{random_word}"
      html = Nokogiri::HTML(generate_and_parse_markdown(with_user))
      expect(html.search("a")).to be_empty
    end
  end

  context "when provided with nested links" do
    it "does not generated nested link tags" do
      nested_links = generate_and_parse_markdown("[[](http://b)](http://a)")
      nested_links = Nokogiri::HTML(nested_links).at("p").inner_html
      attrs = "target=\"_blank\" rel=\"noopener noreferrer\""
      expect(nested_links).to eq("[<a href=\"http://b\" #{attrs}></a>](<a href=\"http://a\" #{attrs}>http://a</a>)")
    end
  end

  context "when provided with liquid tags" do
    it "does not raises error if liquid tag was used incorrectly" do
      bad_ltag = "{% #{random_word} %}"
      expect { generate_and_parse_markdown(bad_ltag) }.not_to raise_error
    end
  end

  context "when rendering a quote liquid tag through the full pipeline" do
    it "preserves the quote tag HTML structure" do
      markdown = '{% quote author="Jane Doe" role="CTO" link="https://example.com" %}Great platform!{% endquote %}'
      result = generate_and_parse_markdown(markdown)
      quote = Nokogiri::HTML.fragment(result).at_css(".ltag-quote")

      expect(quote).to be_present
      expect(quote["class"].split).to include("ltag-quote--with-source")
      expect(result).to include("ltag-quote__body")
      expect(result).to include("ltag-quote__footer")
      expect(result).to include("Jane Doe")
      expect(result).to include("Great platform!")
      expect(result).not_to include("<pre><code>")
    end
  end

  context "when provided with kbd tag" do
    it "leaves the kbd tag in place" do
      inline_kbd = generate_and_parse_markdown("<kbd>Ctrl</kbd> + <kbd>,</kbd>")
      inline_kbd = Nokogiri::HTML(inline_kbd).at("p").inner_html
      expect(inline_kbd).to eq("<kbd>Ctrl</kbd> + <kbd>,</kbd>")
    end
  end

  describe "#tags_used" do
    let(:parsed_markdown) { described_class.new("{% youtube oHg5SJYRHA0 %}") }

    it "returns empty if no tag was used" do
      expect(basic_parsed_markdown.tags_used).to eq([])
    end

    it "return tags used if it was used" do
      expect(parsed_markdown.tags_used).to eq([YoutubeTag])
    end
  end

  context "when using gifs from Giphy as images" do
    let(:giphy_markdown_texts) do
      %w(
        ![source](https://media.giphy.com/media/3ow0TN2M8TH2aAn67F/giphy.gif)
        ![social](https://media.giphy.com/media/3ow0TN2M8TH2aAn67F/giphy.gif)
        ![small](https://media.giphy.com/media/3ow0TN2M8TH2aAn67F/200w_d.gif)
      )
    end

    it "does not wrap giphy images with Cloudinary" do
      giphy_markdown_texts.each do |body_markdown|
        html = Nokogiri::HTML(generate_and_parse_markdown(body_markdown))
        img_src = html.search("img")[0]["src"]
        expect(img_src).not_to include("https://res.cloudinary.com")
      end
    end

    it "uses the raw gif from i.giphy.com" do
      giphy_markdown_texts.each do |body_markdown|
        html = Nokogiri::HTML(generate_and_parse_markdown(body_markdown))
        img_src = html.search("img")[0]["src"]
        expect(img_src).to start_with("https://i.giphy.com")
      end
    end
  end

  context "when an image is used" do
    let(:markdown_with_img) { "![](https://image.com/image.jpg)" }

    it "wraps image in link" do
      expect(generate_and_parse_markdown(markdown_with_img)).to include("<a")
    end

    it "wraps the image with Cloudinary", :cloudinary do
      expect(generate_and_parse_markdown(markdown_with_img))
        .to include("https://res.cloudinary.com")
    end
  end

  context "when plain html image is used" do
    let(:markdown_with_img) { "<img src='https://image.com/image.jpg' />" }

    it "wraps image in link" do
      expect(generate_and_parse_markdown(markdown_with_img)).to include("<a")
    end

    it "wraps the image with Cloudinary", :cloudinary do
      expect(generate_and_parse_markdown(markdown_with_img))
        .to include("https://res.cloudinary.com")
    end
  end

  context "when a colon emoji is used" do
    it "doesn't change text in codeblock" do
      result = generate_and_parse_markdown("<span>:o:<code>:o:</code>:o:<code>:o:</code>:o:<span>:o:</span>:o:</span>")
      expect(result).to include("<span>⭕<code>:o:</code>⭕<code>:o:</code>⭕<span>⭕</span>⭕</span>")
    end
  end

  context "when using Liquid variables" do
    it "allows Liquid variables syntax outside of codeblocks, but does not render them" do
      expect { generate_and_parse_markdown("{{ 'something' }}") }.not_to raise_error
    end

    it "allows Liquid variables syntax in codeblocks, but does not render them" do
      expect { generate_and_parse_markdown("```\n{{ 'something' }}\n```") }.not_to raise_error
    end

    it "renders the text in the codeblock properly" do
      result = generate_and_parse_markdown("```\n{{ 'something' }}\n```")
      expect(result).to include("{{ 'something' }}")
    end

    it "allows Liquid variables within inline code" do
      expect { generate_and_parse_markdown("`{{ 'something' }}`") }.not_to raise_error
    end

    it "renders the inline code with the text properly" do
      result = generate_and_parse_markdown("`{{ 'something' }}`")
      expect(result).to include("{{ 'something' }}")
    end

    it "renders nested lists without linebreaks" do
      result = generate_and_parse_markdown("- [A](#a)\n  - [B](#b)\n- [C](#c)")
      expect(result).not_to include("<br>")
    end
  end

  context "when word as snake case" do
    it "doesn't change word" do
      code_block = "word_italic_"
      expect(generate_and_parse_markdown(code_block)).to include("word_italic_")
    end
  end

  context "when double underline" do
    it "renders italic" do
      code_block = "word__italic__"
      expect(generate_and_parse_markdown(code_block)).to include("word_<em>italic</em>_")
    end
  end

  context "when adding syntax highlighting" do
    it "defaults to plaintext" do
      code_block = "```\ntext\n````"
      expect(generate_and_parse_markdown(code_block)).to include("highlight plaintext")
    end

    it "adds correct syntax highlighting to codeblocks when the hint is not lowercase" do
      code_block = "```Ada\n with Ada.Directories;\n```"
      expect(generate_and_parse_markdown(code_block)).to include("highlight ada")
    end

    it "adds correct syntax highlighting to codeblocks when the hint is lowercase" do
      code_block = "```ada\n with Ada.Directories;\n```"
      expect(generate_and_parse_markdown(code_block)).to include("highlight ada")
    end

    %w[gjs gts].each do |hint|
      it "adds #{hint} syntax highlighting to Ember template tag codeblocks" do
        code_block = <<~MARKDOWN
          ```#{hint}
          import UiList from 'my-app/components/ui/list';

          <template>
            <UiList @items={{@items}} />
          </template>
          ```
        MARKDOWN

        output = generate_and_parse_markdown(code_block)

        expect(output).to include("highlight #{hint}")
        expect(output).to exclude("highlight plaintext")
        expect(output).to include('<span class="k">import</span>')
        expect(output).to include('<span class="k">template</span>')
      end
    end
  end

  context "when rendering mermaid diagrams" do
    let(:diagram) { "```mermaid\ngraph TD;\n    A-->B;\n    A-->C;\n```" }

    it "keeps the data-lang hook through sanitization" do
      output = generate_and_parse_markdown(diagram)

      expect(output).to include('data-lang="mermaid"')
      expect(output).to include("graph TD;")
    end

    it "does not syntax highlight the diagram source" do
      output = generate_and_parse_markdown(diagram)

      expect(output).not_to include("highlight")
      expect(output).not_to include("js-actions-panel")
    end

    it "escapes HTML embedded in the diagram source" do
      code_block = %(```mermaid\ngraph TD\nA["<img src=x onerror=alert(1)>"]-->B\n```)
      output = generate_and_parse_markdown(code_block)

      expect(output).to include('data-lang="mermaid"')
      expect(output).not_to include("<img")
      expect(output).not_to include("onerror=alert(1)>")
    end

    it "leaves emoji shortcodes in the diagram source untouched" do
      code_block = "```mermaid\nsequenceDiagram\n    Alice->>John: Hello :smile:\n```"
      output = generate_and_parse_markdown(code_block)

      expect(output).to include(":smile:")
    end

    it "leaves mentions in the diagram source unlinked" do
      user = create(:user)
      code_block = "```mermaid\nsequenceDiagram\n    Alice->>John: ping @#{user.username}\n```"
      output = generate_and_parse_markdown(code_block)

      expect(output).to include("@#{user.username}")
      expect(output).not_to include("mentioned-user")
    end

    it "leaves liquid syntax in the diagram source literal" do
      code_block = "```mermaid\ngraph TD;\n    A[\"{% what %}\"]-->B;\n```"
      output = generate_and_parse_markdown(code_block)

      expect(output).to include("{% what %}")
    end

    it "falls back to a highlighted code block for an oversized diagram" do
      source = "graph TD\n#{"A-->B\n" * 4000}"
      output = generate_and_parse_markdown("```mermaid\n#{source}```")

      expect(output).not_to include('data-lang="mermaid"')
      expect(output).to include("highlight plaintext")
    end
  end

  context "when using a valid attribute" do
    let(:example_text) { "{% liquid example %}" }

    it "prevents the attribute from having Liquid tags inside" do
      text = '<img src="x" alt="{% 404/404#">%}'
      expect(generate_and_parse_markdown(text)).to exclude("{%")
    end

    it "does not scrub attributes in inline code" do
      inline_code = "`#{example_text}`"
      expect(generate_and_parse_markdown(inline_code)).to include(example_text)
      double_fenced_code = "``#{example_text}``"
      expect(generate_and_parse_markdown(double_fenced_code)).to include(example_text)
    end

    it "does not scrub attributes in codeblocks" do
      codeblock = "```\n#{example_text}\n```"
      expect(generate_and_parse_markdown(codeblock)).to include("{%")
      expect(generate_and_parse_markdown(codeblock)).to include("%}")
    end
  end

  context "with additional_liquid_tag_options" do
    it "passes those options to Liquid::Template.parse" do
      # rubocop:disable RSpec/VerifiedDoubles
      #
      # I don't want to delve into the implementation details of liquid to test what the parse
      # method's return value.
      parse_response = double("parse_response", render: "liquified!")
      # rubocop:enable RSpec/VerifiedDoubles

      allow(Liquid::Template).to receive(:parse).and_return(parse_response)
      described_class.new(
        "{% liquid example %}",
        source: :my_source,
        user: :my_user,
        liquid_tag_options: { policy: :my_policy },
      ).finalize
      expect(Liquid::Template).to have_received(:parse)
        .with(
          "<p>{% liquid example %}</p>\n",
          { source: :my_source, policy: :my_policy, user: :my_user },
        )
    end
  end

  it "removes alt text if it's the default 'Image Description'" do
      markdown = '![Image Description](https://example.com/image.jpg)'
      rendered_html = generate_and_parse_markdown(markdown)
    
      expect(rendered_html).to include('<img')
      expect(rendered_html).to include('src="https://example.com/image.jpg"')
      expect(rendered_html).not_to include('alt="Image Description"')
  end

  context "when escaped pipes (\\|) are used in markdown" do
    it "renders \\| inside a table cell as a literal pipe and keeps the table intact" do
      markdown = <<~MD
        | input | result |
        |-------|--------|
        | a\\|b | c\\|d  |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to include("<table")
      expect(output).to match(%r{<td[^>]*>\s*a\|b\s*</td>})
      expect(output).to match(%r{<td[^>]*>\s*c\|d\s*</td>})
    end

    it "leaves \\| inside fenced code blocks unchanged" do
      markdown = <<~MD
        ```
        a\\|b
        ```
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to include("a\\|b")
      expect(output).not_to include("&#124;")
    end

    it "leaves \\| inside tilde fenced code blocks unchanged" do
      markdown = <<~MD
        ~~~
        a\\|b
        ~~~
      MD
      output = described_class.new(markdown).convert_escaped_pipes_outside_codeblocks(markdown)

      expect(output).to include("a\\|b")
      expect(output).not_to include("&#124;")
    end

    it "leaves \\| inside multi-backtick inline code unchanged" do
      markdown = "`` a\\|b ``"
      output = described_class.new(markdown).convert_escaped_pipes_outside_codeblocks(markdown)

      expect(output).to include("a\\|b")
      expect(output).not_to include("&#124;")
    end

    it "renders \\| in regular prose as a literal pipe" do
      output = generate_and_parse_markdown('text a\\|b end')

      expect(output).to include("a|b")
    end

    it "does not consume the backslash in \\\\| (escaped backslash before a pipe)" do
      input = "leave \\\\|alone"

      result = described_class.new(input).convert_escaped_pipes_outside_codeblocks(input)

      expect(result).to eq(input)
      expect(result).not_to include("&#124;")
    end

    it "does not alter tables that contain no escaped pipes" do
      markdown = <<~MD
        | input | result |
        |-------|--------|
        | foo   | bar    |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to include("<table")
      expect(output).to match(%r{<td[^>]*>\s*foo\s*</td>})
      expect(output).to match(%r{<td[^>]*>\s*bar\s*</td>})
      expect(output).not_to include("&#124;")
    end
  end

  context "when markdown tables use column alignment" do
    it "centers a column declared with :---:" do
      markdown = <<~MD
        | h |
        | :---: |
        | c |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to match(/<th[^>]*style="text-align: center"[^>]*>/)
      expect(output).to match(/<td[^>]*style="text-align: center"[^>]*>/)
    end

    it "right-aligns a column declared with ---:" do
      markdown = <<~MD
        | h |
        | ---: |
        | c |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to match(/<th[^>]*style="text-align: right"[^>]*>/)
      expect(output).to match(/<td[^>]*style="text-align: right"[^>]*>/)
    end

    it "left-aligns a column declared with :---" do
      markdown = <<~MD
        | h |
        | :--- |
        | c |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to match(/<th[^>]*style="text-align: left"[^>]*>/)
      expect(output).to match(/<td[^>]*style="text-align: left"[^>]*>/)
    end

    it "applies per-column alignment in a mixed table" do
      markdown = <<~MD
        | left | center | right |
        | :--- | :----: | ----: |
        | a | b | c |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to include('style="text-align: left"')
      expect(output).to include('style="text-align: center"')
      expect(output).to include('style="text-align: right"')
    end

    it "leaves cells unstyled when no alignment is declared" do
      markdown = <<~MD
        | h |
        | --- |
        | c |
      MD
      output = generate_and_parse_markdown(markdown)

      expect(output).to include("<table")
      expect(output).not_to include("text-align")
      expect(output).not_to include("style=")
    end
  end

  describe "#calculate_reading_time" do
    let(:three_hundred_words) { Array.new(300, "word").join(" ") }

    it "calculates reading time via MarkdownProcessor::ReadingTime" do
      expect(described_class.new(three_hundred_words).calculate_reading_time).to eq(2)
    end
  end

  describe "URI and attribute handling across Markdown and Liquid passes" do
    it "rejects non-http(s) URLs in cta liquid tags" do
      markdown = "{% cta javascript:alert(1) %}Press this button{% endcta %}"

      expect do
        generate_and_parse_markdown(markdown)
      end.to raise_error(StandardError, /Invalid URL for 'link'/)
    end

    it "escapes quotes in markdown image attributes during the second pass" do
      markdown = "<div>\n![x\" onerror=\"alert(1)](https://example.com/a.png)\n</div>"
      output = generate_and_parse_markdown(markdown)
      doc = Nokogiri::HTML.fragment(output)
      img = doc.at_css("img")

      expect(img).to be_present
      expect(img["onerror"]).to be_nil
    end

    it "omits non-http(s) links during the second pass" do
      markdown = "<div>\n[click](javascript:alert(1))\n</div>"
      output = generate_and_parse_markdown(markdown)

      expect(output).not_to include("javascript:")
    end

    it "removes unsupported attributes from elements with highlight classes or nested in code tags" do
      img_payload = '<img class="highlight" src="https://example.com/x.png" onerror="alert(1)">'
      span_payload = '<code><span onclick="alert(1)">click</span></code>'

      img_output = generate_and_parse_markdown(img_payload)
      span_output = generate_and_parse_markdown(span_payload)

      expect(img_output).not_to include("onerror")
      expect(span_output).not_to include("onclick")
    end

    it "post-processes canonical rendered articles without Nokogiri DOM parsing when no images or alerts are present",
       :aggregate_failures do
      markdown = <<~MARKDOWN
        Hello :joy: [GitHub](https://github.com/forem)

        ```ruby
        puts "hi"
        ```
      MARKDOWN

      # Warm the fullscreen action SVG cache once before observing finalize_html DOM/XML parses.
      generate_and_parse_markdown("```ruby\n1\n```")
      output = generate_and_parse_markdown(markdown)
      expect(output).to include("😂", 'target="_blank"', "js-code-highlight", "js-fullscreen-code-action")

      canonical_html = <<~HTML
        <p>Hello :joy: <a href="https://github.com/forem">GitHub</a></p>
        <div class="highlight"><pre class="highlight ruby"><code>puts "hi"
        </code></pre></div>
      HTML

      allow(Nokogiri).to receive(:HTML).and_call_original
      allow(Nokogiri::HTML).to receive(:parse).and_call_original
      allow(Nokogiri::HTML).to receive(:fragment).and_call_original
      allow(Nokogiri::HTML4::Document).to receive(:parse).and_call_original
      allow(Nokogiri::HTML4::DocumentFragment).to receive(:parse).and_call_original
      allow(Nokogiri::XML::Document).to receive(:parse).and_call_original

      finalized = described_class.new(markdown).__send__(
        :finalize_html,
        canonical_html,
        { width: 800, synchronous_detail_detection: false },
      )

      expect(Nokogiri).not_to have_received(:HTML)
      expect(Nokogiri::HTML).not_to have_received(:parse)
      expect(Nokogiri::HTML).not_to have_received(:fragment)
      expect(Nokogiri::HTML4::Document).not_to have_received(:parse)
      expect(Nokogiri::HTML4::DocumentFragment).not_to have_received(:parse)
      expect(Nokogiri::XML::Document).not_to have_received(:parse)
      expect(finalized).to include("😂", 'target="_blank"', "js-code-highlight", "js-fullscreen-code-action")
    end

    it "prefixes and probes images only once when native postprocessing declines", :aggregate_failures do
      image_url = "https://dummyimage.com/100x100"
      allow(SafeFastImage).to receive(:size).and_return([100, 100])
      allow(Images::Optimizer).to receive(:call).and_return(image_url)

      html = "<ul><li><br></li></ul>\n<p><img src=\"#{image_url}\" alt=\"img\"></p>\n"
      output = described_class.new("").__send__(
        :finalize_html,
        html,
        { width: 800, synchronous_detail_detection: true },
      )

      expect(SafeFastImage).to have_received(:size).once
      expect(Images::Optimizer).to have_received(:call).once
      expect(output).not_to include("<br>")
      expect(output).to include("article-body-image-wrapper", 'loading="lazy"')
    end

    it "resolves mentions formed after list linebreak removal", :aggregate_failures do
      user = create(:user, username: "alice")
      html = "<ul>\n<li>@ali<br>ce</li>\n</ul>\n"
      output = described_class.new("").__send__(
        :finalize_html,
        html,
        { width: 800, synchronous_detail_detection: false },
      )

      expect(output).not_to include("<br>")
      expect(output).to include("<a class=\"mentioned-user\"", "/#{user.username}\">@#{user.username}</a>")
    end
  end

  describe "native rendered markdown sanitization parity" do
    let(:in_domain_markdown) do
      <<~MARKDOWN
        # Heading

        Some **bold** text with a [link](https://example.com) and <span onclick="x()">inline html</span>.

        ```ruby
        def hello; end
        ```

        | Left | Center |
        |:-----|:------:|
        | a    | b      |
      MARKDOWN
    end

    let(:fallback_markdown) do
      <<~MARKDOWN
        #{in_domain_markdown}

        <a href="javascript:alert(1)">fallback trigger</a>
      MARKDOWN
    end

    it "renders the same HTML through #finalize with and without the native sanitizer" do
      native_results = []
      allow(ForemNative).to receive(:sanitize_rendered_markdown).and_wrap_original do |method, *args|
        method.call(*args).tap { |res| native_results << res }
      end

      native_html = described_class.new(in_domain_markdown).finalize
      expect(native_results).not_to be_empty
      expect(native_results).to all(be_a(String))

      allow(ForemNative).to receive(:sanitize_rendered_markdown).and_return(nil)
      legacy_html = described_class.new(in_domain_markdown).finalize

      expect(native_html).to eq(legacy_html)
      expect(native_html).not_to include("onclick")
    end

    it "falls back identically through #finalize for out-of-domain unsafe links" do
      native_html = described_class.new(fallback_markdown).finalize

      allow(ForemNative).to receive(:sanitize_rendered_markdown).and_return(nil)
      legacy_html = described_class.new(fallback_markdown).finalize

      expect(native_html).to eq(legacy_html)
      expect(native_html).not_to include("javascript:", "onclick")
    end

    it "renders the same HTML through #evaluate_markdown with and without the native allowlist sanitizer" do
      native_results = []
      allow(ForemNative).to receive(:sanitize_html_allowlist).and_wrap_original do |method, *args|
        method.call(*args).tap { |res| native_results << res }
      end

      native_html = described_class.new(in_domain_markdown).evaluate_markdown
      expect(native_results).not_to be_empty
      expect(native_results).to all(be_a(String))

      allow(ForemNative).to receive(:sanitize_html_allowlist).and_return(nil)
      legacy_html = described_class.new(in_domain_markdown).evaluate_markdown

      expect(native_html).to eq(legacy_html)
    end
  end
end
