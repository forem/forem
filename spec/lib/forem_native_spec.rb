require "rails_helper"
require "exifr/jpeg"

RSpec.describe ForemNative do
  let(:legacy_split_word_count) do
    ->(content) { content.to_s.split(/\W+/).count }
  end

  let(:legacy_calculate_reading_time) do
    ->(content) { (legacy_split_word_count.call(content) / 275.0).ceil }
  end

  describe ".aggregate_transcript_redactions" do
    let(:metadata_builder) { AgentSessionParsers::RedactionMetadata }
    let(:scrubber) { AgentSessionParsers::SensitiveDataScrubber }

    def redaction_counts_from_ruby(messages)
      Array(messages).each_with_object(Hash.new(0)) do |message, counts|
        Array(message.dig("metadata", "redactions")).each do |redaction|
          name = (redaction["name"] || redaction["pattern_name"]).to_s.strip
          count = (redaction["count"] || redaction["match_count"]).to_i
          counts[name] += count if name.present? && count.positive?
        end
      end
    end

    def redaction_report_from_ruby(counts)
      counts.sort_by { |_, count| -count }.map { |name, count| { "name" => name, "count" => count } }
    end

    def message_with_redactions(*rows)
      { "role" => "user", "metadata" => { "redactions" => rows } }
    end

    it "matches the Ruby aggregation and final report for 1,200 seeded transcripts" do
      random = Random.new(424_242)
      names = ["", "\0Key\r\n", "Key", "  😀 東京 ", "\u00a0\u3000", "&amp;", "a'b", "\tToken", "Other"]

      1_200.times do
        messages = Array.new(random.rand(0..18)) do
          next [{}, { "metadata" => nil }, { "metadata" => {} }].sample(random: random) if random.rand(4).zero?

          rows = Array.new(random.rand(0..6)) do
            name = names.sample(random: random)
            count = random.rand(-3..7)
            if random.rand(2).zero?
              { "name" => name, "count" => count, "match_count" => 100 }
            else
              { "name" => false, "pattern_name" => name, "match_count" => count }
            end
          end
          message_with_redactions(*rows)
        end
        expected_counts = redaction_counts_from_ruby(messages)
        expect(described_class.aggregate_transcript_redactions(messages).to_a).to eq(expected_counts.to_a)
        expected_report = redaction_report_from_ruby(expected_counts)
        expect(metadata_builder.from_messages(messages).to_json).to eq(expected_report.to_json)

        server_redactions = Array.new(random.rand(0..3)) do
          scrubber::Redaction.new(pattern_name: names.sample(random: random), match_count: random.rand(1..4))
        end
        result = scrubber::Result.new(scrubbed_data: { "messages" => messages }, redactions: server_redactions)
        merged_counts = expected_report.each_with_object(Hash.new(0)) { |row, acc| acc[row["name"]] = row["count"] }
        server_redactions.each { |row| merged_counts[row.pattern_name] += row.match_count }
        expect(metadata_builder.for_scrub_result(result).to_json)
          .to eq({ "redactions" => redaction_report_from_ruby(merged_counts) }.to_json)
      end
    end

    it "handles zero-redaction messages, alias fallbacks, and truthy falsy-looking primary values" do
      expect(described_class.aggregate_transcript_redactions([])).to eq({})
      expect(described_class.aggregate_transcript_redactions([{ "role" => "user" }, {}.compare_by_identity])).to eq({})

      messages = [
        message_with_redactions(
          { "pattern_name" => "Home", "match_count" => 2 },
          { "name" => "", "pattern_name" => "Ignored", "count" => 3 },
          { "name" => "ZeroCount", "count" => 0, "match_count" => 5 },
        ),
      ]
      expect(described_class.aggregate_transcript_redactions(messages)).to eq({ "Home" => 2 })
      expect(metadata_builder.from_messages(messages)).to eq([{ "name" => "Home", "count" => 2 }])
    end

    it "defers coercion, Ruby hash behavior, overflow and unusual string encodings to Ruby" do
      row = { "name" => "Home", "count" => 1 }
      custom_name = +"original"
      def custom_name.strip
        "override"
      end
      singleton_hash = message_with_redactions(row)
      def singleton_hash.custom_helper
        true
      end
      hash_subclass = Class.new(Hash)
      default_proc_calls = 0
      default_proc_hash = Hash.new do |_hash, _key|
        default_proc_calls += 1
        { "redactions" => [row] }
      end
      invalid_utf8 = (+"\xFF").force_encoding("UTF-8")

      messages_sets = [
        nil,
        [default_proc_hash],
        [Hash.new({ "redactions" => [row] })],
        [{ "metadata" => { "redactions" => [row] }.compare_by_identity }],
        [singleton_hash],
        [hash_subclass.new.merge(message_with_redactions(row))],
        Class.new(Array).new([message_with_redactions(row)]),
        [message_with_redactions(row.merge("count" => "12 tokens"))],
        [message_with_redactions(row.merge("count" => 1e-7))],
        [message_with_redactions(row.merge("count" => 2**70))],
        [message_with_redactions(row.merge("count" => (2**63) - 1), row)],
        [message_with_redactions(row.merge("name" => "Home".b))],
        [message_with_redactions(row.merge("name" => "Home".encode("US-ASCII")))],
        [message_with_redactions(row.merge("name" => "café".encode("ISO-8859-1")))],
        [message_with_redactions(row.merge("name" => custom_name))],
      ]

      expect(described_class.aggregate_transcript_redactions([default_proc_hash])).to be_nil
      expect(default_proc_calls).to eq(0)
      invalid_utf8_messages = [message_with_redactions(row.merge("name" => invalid_utf8))]
      expect(described_class.aggregate_transcript_redactions(invalid_utf8_messages)).to be_nil

      messages_sets.each do |messages|
        expect(described_class.aggregate_transcript_redactions(messages)).to be_nil
        expected_report = redaction_report_from_ruby(redaction_counts_from_ruby(messages))
        expect(metadata_builder.from_messages(messages)).to eq(expected_report)
        expect(metadata_builder.from_messages(messages).map { |entry| entry["name"].encoding })
          .to eq(expected_report.map { |entry| entry["name"].encoding })
      end
    end

    it "defers to Ruby for invalid nested metadata and preserves its error" do
      messages = [{ "metadata" => [] }]
      expect(described_class.aggregate_transcript_redactions(messages)).to be_nil
      expect { metadata_builder.from_messages(messages) }.to raise_error(TypeError)
    end
  end

  describe ".json_encoded_size (normalized transcript validation)" do
    let(:validator) { AgentSessionParsers::NormalizedDataValidator }

    # Builds a minimal valid normalized transcript fixture wrapping the given text value.
    def transcript_with(value)
      { "messages" => [{ "role" => "user", "content" => [{ "type" => "text", "text" => value }] }] }
    end

    it "counts exact encoded bytes for scalars, controls, Unicode, HTML, CRLF and nested containers" do
      values = [nil, true, false, 0, -(2**63), (2**63) - 1, :symbol, [], {}, "", "é 😀 漢字",
                "<>& \"quoted\" \\ \r\n\t", (0..31).map(&:chr).join, "\u2028\u2029",
                { "a" => [nil, false, {}, [], { "key" => "&#64; &amp;" }] }]
      escape_modes = [true, false]
      values.each do |value|
        escape_modes.each do |escape_html|
          expected = ActiveSupport::JSON.encode(value, escape_html_entities: escape_html).bytesize
          expect(described_class.json_encoded_size(value, escape_html_entities: escape_html)).to eq(expected)
        end
      end
    end

    it "declines values requiring Ruby conversions, custom methods or unsupported encodings" do
      custom = { "messages" => [] }
      def custom.to_json(*)
        '"custom"'
      end
      values = [1.25, Float::NAN, Float::INFINITY, 2**70, Time.zone.at(0), Object.new,
                "safe".html_safe, "binary".b, "é".encode("ISO-8859-1"), "\xFF".force_encoding("UTF-8"),
                Class.new(Array).new, Class.new(Hash).new, Class.new(String).new("text"),
                { a: 1 }, { a: 2 }.merge("a" => 1), { nil => "x" }, custom,
                100.times.reduce([]) { |acc, _elem| [acc] }]
      values.each { |value| expect(described_class.json_encoded_size(value)).to be_nil }
      expect(validator.new(custom).__send__(:native_json_size)).to be_nil
      expect(validator.new(custom).__send__(:legacy_json_size)).to eq(custom.to_json.bytesize)
    end

    it "preserves fallback results and errors for out-of-domain transcript values" do
      [1.25, 1e-7, 2**70, "safe".html_safe, "binary".b, { a: 1 }, Time.zone.at(0)].each do |value|
        data = transcript_with(value)
        expect(described_class.json_encoded_size(data)).to be_nil
        instance = validator.new(data)
        expect(instance.__send__(:validate_size)).to be_empty
        expect(instance.__send__(:legacy_json_size)).to eq(data.to_json.bytesize)
      end
      invalid = transcript_with("\xFF".force_encoding("UTF-8"))
      expect { validator.validate(invalid) }.to raise_error(JSON::GeneratorError)
    end

    it "defers cycles to the legacy serializer" do
      cyclic = []
      cyclic << cyclic
      expect(described_class.json_encoded_size(cyclic)).to be_nil
    end

    it "matches native sizes and end-to-end validation for 1,000 seeded randomized transcripts" do
      rng = Random.new(424_242)
      fragments = ["abc", "<>&", "\u2028", "\u2029", "😀", "漢字", "\0", "\r\n", "\\", '\"', "&#64;"]
      stub_const("AgentSessionParsers::NormalizedDataValidator::MAX_JSON_SIZE", 400)
      1_000.times do
        text = Array.new(rng.rand(0..30)) { fragments.sample(random: rng) }.join
        data = transcript_with(text)
        data["metadata"] = { "values" => [rng.rand(-(2**63)..((2**63) - 1)), nil, true, false, text] }
        instance = validator.new(data)
        expected_size = data.to_json.bytesize
        expect(described_class.json_encoded_size(data)).to eq(expected_size)
        # Exercise both accepted and rejected payloads without allocating 10 MB per iteration.
        expected = if expected_size > validator::MAX_JSON_SIZE
                     ["Normalized data is too large (#{expected_size} bytes, max #{validator::MAX_JSON_SIZE})"]
                   else
                     []
                   end
        expect(instance.validate.map(&:message)).to eq(expected)
      end
    end
  end

  describe ".validate_agent_session_data" do
    let(:validator) { AgentSessionParsers::NormalizedDataValidator }

    def valid_transcript(overrides = {})
      {
        "messages" => [
          { "role" => "user", "content" => [{ "type" => "text", "text" => "Hello" }] },
          { "role" => "assistant", "content" => [{ "type" => "tool_call", "name" => "Read", "input" => "/a" }] },
        ],
        "metadata" => { "tool_name" => "claude_code" }
      }.merge(overrides)
    end

    it "matches legacy_validate across structural, role, content, block, error-cap, and size edge cases" do
      cases = [
        nil,
        [],
        "not a hash",
        42,
        {},
        { "metadata" => {} },
        { "messages" => "not an array", "metadata" => "also bad" },
        { "messages" => [], "metadata" => "bad" },
        { "messages" => [], "metadata" => nil },
        { "messages" => [] },
        { "messages" => [nil, "str", 123, []] },
        { "messages" => [{ "role" => "system", "content" => [{ "type" => "text" }] }] },
        { "messages" => [{ "role" => nil, "content" => [{ "type" => "text" }] }] },
        { "messages" => [{ "role" => 123, "content" => [{ "type" => "text" }] }] },
        { "messages" => [{ "role" => true, "content" => [{ "type" => "text" }] }] },
        { "messages" => [{ "role" => false, "content" => [{ "type" => "text" }] }] },
        { "messages" => [{ "role" => :user, "content" => [{ "type" => "text" }] }] },
        # Content key appearing before role key when both are invalid must keep role error first.
        { "messages" => [{ "content" => "nope", "role" => "bad" }] },
        { "messages" => [{ "content" => [{ "type" => "image" }], "role" => "bad" }] },
        # 4 prior errors + message with both invalid role and non-array content produces 6 errors.
        { "messages" => [nil, nil, nil, nil, { "role" => "bad", "content" => "bad" }, nil] },
        # 4 prior errors + message with invalid role and array content stops before inspecting blocks.
        { "messages" => [nil, nil, nil, nil, { "role" => "bad", "content" => [{ "type" => "bad" }] }] },
        { "messages" => [{ "role" => "user", "content" => ["non-obj", {}, { "type" => :text }, { "type" => 7 }] }] },
        valid_transcript,
      ]

      cases.each do |data|
        instance = validator.new(data)
        expected = instance.__send__(:legacy_validate).map(&:message)
        actual = described_class.validate_agent_session_data(
          data,
          max_messages: validator::MAX_MESSAGES,
          max_json_size: validator::MAX_JSON_SIZE,
          escape_html_entities: ActiveSupport::JSON::Encoding.escape_html_entities_in_json,
          check_size: true,
        )
        expect(actual).to eq(expected), "mismatch for #{data.inspect}"
        expect(instance.validate.map(&:message)).to eq(expected)
      end
    end

    it "enforces max_messages and exact max_json_size boundaries" do
      data = valid_transcript("metadata" => { "text" => "<>&😀\u2028" })
      expect(
        described_class.validate_agent_session_data(
          data, max_messages: 1, max_json_size: 10_000, escape_html_entities: true, check_size: true
        ),
      ).to eq(["Too many messages (max 1)"])

      [true, false].each do |escape_html|
        exact = ActiveSupport::JSON.encode(data, escape_html_entities: escape_html).bytesize
        expect(
          described_class.validate_agent_session_data(
            data, max_messages: 10, max_json_size: exact, escape_html_entities: escape_html, check_size: true
          ),
        ).to eq([])
        expect(
          described_class.validate_agent_session_data(
            data, max_messages: 10, max_json_size: exact - 1, escape_html_entities: escape_html, check_size: true
          ),
        ).to eq(["Normalized data is too large (#{exact} bytes, max #{exact - 1})"])
      end
    end

    it "returns :needs_legacy_size for out-of-domain size values and nil for Ruby-only edge cases" do
      [1.25, 1e-7, 2**70, "safe".html_safe, "binary".b, { a: 1 }, Time.zone.at(0)].each do |val|
        data = valid_transcript("metadata" => { "v" => val })
        expect(
          described_class.validate_agent_session_data(
            data, max_messages: 10, max_json_size: 10_000, escape_html_entities: true, check_size: true
          ),
        ).to eq(:needs_legacy_size)
        expect(validator.validate(data)).to be_empty
      end

      custom = valid_transcript
      def custom.to_json(*)
        '"custom"'
      end
      default_hash = Hash.new("user")
      default_hash["content"] = [{ "type" => "text" }]

      cbi_top = {}.compare_by_identity
      cbi_top[+"messages"] = []
      cbi_msg = {}.compare_by_identity
      cbi_msg[+"role"] = "user"
      cbi_msg[+"content"] = [{ "type" => "text" }]
      cbi_block = {}.compare_by_identity
      cbi_block[+"type"] = "text"

      defer_cases = [
        custom,
        Class.new(Hash).new,
        cbi_top,
        { "messages" => Class.new(Array).new },
        { "messages".b => [] },
        { "messages" => [default_hash] },
        { "messages" => [cbi_msg] },
        { "messages" => [{ "role" => "user", "content" => [cbi_block] }] },
        { "messages" => [{ "role" => { "a" => 1 }, "content" => [] }] },
        { "messages" => [{ "role" => "user", "content" => [{ "type" => [1] }] }] },
      ]

      defer_cases.each do |data|
        expect(
          described_class.validate_agent_session_data(
            data, max_messages: 10, max_json_size: 10_000, escape_html_entities: true, check_size: true
          ),
        ).to be_nil
        instance = validator.new(data)
        expect(instance.validate.map(&:message)).to eq(instance.__send__(:legacy_validate).map(&:message))
      end
    end

    def random_content_block(rng, block_types, fragments)
      return "non-obj" if rng.rand < 0.08

      btype = rng.rand < 0.85 ? %w[text tool_call].sample(random: rng) : block_types.sample(random: rng)
      text = Array.new(rng.rand(0..8)) { fragments.sample(random: rng) }.join
      { "type" => btype, "text" => text }
    end

    def random_message(rng, roles, block_types, fragments)
      return [nil, "bad", 99].sample(random: rng) if rng.rand < 0.08

      role = rng.rand < 0.85 ? %w[user assistant].sample(random: rng) : roles.sample(random: rng)
      content = if rng.rand < 0.1
                  "not-array"
                else
                  Array.new(rng.rand(0..4)) { random_content_block(rng, block_types, fragments) }
                end
      rng.rand < 0.5 ? { "role" => role, "content" => content } : { "content" => content, "role" => role }
    end

    it "matches legacy_validate across 1,000 seeded randomized transcripts (valid, invalid, and size-limited)" do
      rng = Random.new(424_242)
      roles = ["user", "assistant", "system", "", nil, 42, :user]
      block_types = ["text", "tool_call", "image", "", nil, :text]
      fragments = ["abc", "<>&", "\u2028", "😀", "漢字", "\r\n", "\\", '\"']
      invalid_roots = [nil, [], "bad", { "metadata" => {} }, { "messages" => "nope" },
                       { "messages" => [], "metadata" => 1 }]
      stub_const("AgentSessionParsers::NormalizedDataValidator::MAX_MESSAGES", 12)
      stub_const("AgentSessionParsers::NormalizedDataValidator::MAX_JSON_SIZE", 600)

      1_000.times do |iter|
        data = if (iter % 10).zero?
                 invalid_roots.sample(random: rng)
               else
                 messages = Array.new(rng.rand(0..14)) { random_message(rng, roles, block_types, fragments) }
                 payload = { "messages" => messages }
                 payload["metadata"] = { "tool" => "claude_code", "n" => rng.rand(-100..100) } if rng.rand < 0.7
                 payload
               end

        instance = validator.new(data)
        expected = instance.__send__(:legacy_validate).map(&:message)
        expect(instance.validate.map(&:message)).to eq(expected), "mismatch at iter #{iter}"
      end
    end
  end

  describe ".postprocess_transcript_html and transcript primitives" do
    let(:legacy_wrap) do
      lambda do |html|
        html.gsub(%r{<pre><code>(.*?)</code></pre>}m) do
          %(<pre class="highlight"><code>#{Regexp.last_match(1)}</code></pre>)
        end
      end
    end

    let(:legacy_redact) do
      ->(html) { html.gsub("[REDACTED]", '<span class="agent-session-redacted">[REDACTED]</span>') }
    end

    let(:renderer) { AgentSessionRenderers::MarkdownRenderer }

    it "preserves exact bytes for empty, Unicode, entity, CRLF, nested and adjacent matches" do
      inputs = [
        "", "plain 🚀 日本語\r\n\0", "<pre><code></code></pre>",
        "<pre><code>a\r\n&amp; &#64; 🚀</code></pre><pre><code>b</code></pre>",
        "<pre><code><pre><code>nested</code></pre></code></pre>",
        '<pre class="highlight"><code>[REDACTED]</code></pre>',
        '<pre><code class="ruby">[REDACTED]</code></pre>',
        '<a href="[REDACTED]">&#91;REDACTED] [redacted] [REDACTED]</a>',
        "[REDACTED][REDACTED]<pre><code>[REDACTED]</code></pre>"
      ]

      inputs.each do |html|
        wrapped = legacy_wrap.call(html)
        expect(described_class.wrap_untagged_codeblocks(html)).to eq(wrapped)
        expect(described_class.style_redaction_markers(html)).to eq(legacy_redact.call(html))
        expect(described_class.postprocess_transcript_html(html)).to eq(legacy_redact.call(wrapped))
        expect(described_class.postprocess_transcript_html(html, redact: false)).to eq(wrapped)
      end
    end

    it "returns nil for unsupported types and encodings" do
      inputs = [nil, [], 42, "binary".b, "[REDACTED]".encode("UTF-16LE"), "\xFF".force_encoding("UTF-8")]
      inputs << Class.new(String).new("[REDACTED]")
      inputs << "[REDACTED]".html_safe

      inputs.each do |html|
        expect(described_class.wrap_untagged_codeblocks(html)).to be_nil
        expect(described_class.style_redaction_markers(html)).to be_nil
        expect(described_class.postprocess_transcript_html(html)).to be_nil
      end
    end

    it "returns fresh mutable strings without copying unchanged buffers or mutating the input" do
      html = "plain 🚀".freeze
      result = described_class.postprocess_transcript_html(html)

      expect(result).to eq(html)
      expect(result).not_to equal(html)
      expect(result).not_to be_frozen
      result << "!"
      expect(html).to eq("plain 🚀")
      expect(result.encoding).to eq(Encoding::UTF_8)
    end

    it "defers incomplete blocks and preserves the caller's legacy output" do
      ["<pre><code>[REDACTED]", "<pre><code>ok</code></pre><pre><code>unclosed"].each do |html|
        expect(described_class.postprocess_transcript_html(html)).to be_nil
        expect(renderer.highlight_code_blocks(html, redact: true)).to eq(legacy_redact.call(legacy_wrap.call(html)))
      end
    end

    it "preserves caller output and encoding when binary or safe strings defer" do
      ["<pre><code>🚀 [REDACTED]</code></pre>".b, "<pre><code>[REDACTED]</code></pre>".html_safe].each do |html|
        expected = legacy_redact.call(legacy_wrap.call(html))
        actual = renderer.highlight_code_blocks(html, redact: true)
        expect(actual).to eq(expected)
        expect(actual.encoding).to eq(expected.encoding)
        expect(actual.class).to eq(expected.class)
      end
    end

    it "matches both primitives, the fused kernel and caller across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      parts = [
        "plain 🚀 日本語", "\r\n", "\0", "&amp; &#64; &#91;REDACTED]", "[REDACTED]",
        "<pre><code>", "</code></pre>", "<pre><code>x\n[REDACTED]</code></pre>",
        '<pre class="highlight"><code>[REDACTED]</code></pre>',
        "[redacted]", "<PRE><code>x</code></PRE>", "<pre> <code>x</code></pre>"
      ]

      1_000.times do
        html = Array.new(rng.rand(0..30)) { parts.sample(random: rng) }.join.force_encoding(Encoding::UTF_8)
        wrapped = legacy_wrap.call(html)
        expected = legacy_redact.call(wrapped)

        expect(described_class.wrap_untagged_codeblocks(html) || wrapped).to eq(wrapped)
        expect(described_class.style_redaction_markers(html)).to eq(legacy_redact.call(html))
        native = described_class.postprocess_transcript_html(html)
        expect(native || renderer.highlight_code_blocks(html, redact: true)).to eq(expected)
        expect(renderer.highlight_code_blocks(html, redact: true)).to eq(expected)
        expect(renderer.highlight_code_blocks(html)).to eq(wrapped)
      end
    end
  end

  describe ".available? and Builder.normalized_platform" do
    it "loads the compiled Rust native extension directly" do
      expect(described_class.available?).to be(true)
      expect(described_class.native_loaded?).to be(true)
    end

    it "normalizes OS version suffixes on RUBY_PLATFORM for precompiled binary lookup" do
      expect(ForemNative::Builder.normalized_platform("arm64-darwin23")).to eq("arm64-darwin")
      expect(ForemNative::Builder.normalized_platform("x86_64-darwin22")).to eq("x86_64-darwin")
      expect(ForemNative::Builder.normalized_platform("x86_64-linux-gnu")).to eq("x86_64-linux")
      expect(ForemNative::Builder.normalized_platform("x86_64-linux")).to eq("x86_64-linux")
      expect(ForemNative::Builder.precompiled_binary_exists?).to be(true)
    end
  end

  describe ".split_word_count and .calculate_reading_time" do
    let(:edge_cases) do
      [
        nil,
        "",
        "   ",
        "\n\t\r",
        "... --- !!! ???",
        "🚀 🌟 🎉",
        "hello",
        "hello world",
        "  hello world  ",
        "...hello...world...",
        "\n\thello\n",
        "123_456",
        "café résumé",
        "🚀 hello 🌟",
        "日本語 test 123",
        "```ruby\ndef foo_bar(x = 1)\n  x + 2\nend\n```",
        Array.new(274, "word").join(" "),
        Array.new(275, "word").join(" "),
        " #{Array.new(275, 'word').join(' ')}",
        Array.new(276, "word").join(" "),
        Array.new(550, "word").join(" "),
        Array.new(551, "word").join(" "),
      ]
    end

    it "matches the legacy Ruby reference calculation across all edge cases and boundary conditions" do
      edge_cases.each do |input|
        expected_words = legacy_split_word_count.call(input)
        expected_minutes = legacy_calculate_reading_time.call(input)

        expect(described_class.split_word_count(input)).to eq(expected_words),
                                                           "word count mismatch for #{input.inspect}"
        expect(described_class.calculate_reading_time(input)).to eq(expected_minutes),
                                                                 "reading time mismatch for #{input.inspect}"
      end
    end

    it "passes differential equivalence across 1,000 generated Markdown and Unicode inputs" do
      tokens = [
        "word", "Rust", "Ruby_3_3", "0", "42", " ", "  ", "\n", "\r\n", "\t",
        ".", ",", "!", "-", "_", "`", "```", "|", "\\|", "é", "ü", "🚀", "中",
        "[link](https://dev.to)", "{% raw %}", "## Heading"
      ]
      rng = Random.new(20_261_023)

      1_000.times do |iteration|
        piece_count = rng.rand(0..120)
        sample = Array.new(piece_count) { tokens.sample(random: rng) }.join

        expected_words = legacy_split_word_count.call(sample)
        actual_words = described_class.split_word_count(sample)
        expect(actual_words).to eq(expected_words),
                                "Differential word_count mismatch at iteration #{iteration} for #{sample.inspect}"

        expected_time = legacy_calculate_reading_time.call(sample)
        actual_time = described_class.calculate_reading_time(sample)
        expect(actual_time).to eq(expected_time),
                               "Differential reading_time mismatch at iteration #{iteration} for #{sample.inspect}"
      end
    end
  end

  describe ".color_brightness" do
    let(:legacy_brightness) do
      lambda do |hex, amount, only_values|
        rgb = hex.match(/^#?(?<r>..)(?<g>..)(?<b>..)$/).named_captures.to_h { |key, color| [key.to_sym, color.hex] }
        rgb = rgb.transform_values { |color| (color * amount).round }
        only_values ? format("%<r>d, %<g>d, %<b>d", rgb) : format("#%<r>02x%<g>02x%<b>02x", rgb)
      rescue StandardError
        hex
      end
    end

    let(:edge_hexes) do
      [
        nil, "", "#", "#fff", "#12345", "#1234567", "##12345", "#ccddee", "ccddee", "#CCDDEE", "#000000",
        "#ffffff", "#-1-1-1", "#0x0x0x", "# 1 2 3", "#1_2_3_", "#12345g", "#ccddee\n", "\n#ccddee",
        "foo\n#ccddee", "#ccddee\r\n", "#éééééé", "#🚀🚀🚀", "#日本語", "#ccddee".encode("UTF-16LE"),
        "#ccddee".b, :"#ccddee"
      ]
    end

    let(:edge_amounts) do
      [1, 0, -1, 2, 0.0, -0.0, 0.5, 0.625, 0.8, 0.88, 1.0, 1.35, -0.4, -0.6, 1e300, -1e300, 2**40,
       Float::INFINITY, -Float::INFINITY, Float::NAN, Rational(1, 2), nil, "1"] +
        Color::CompareHex::ACCENT_MODIFIERS
    end

    it "matches the legacy Ruby reference across edge-case hexes and amounts" do
      edge_hexes.product(edge_amounts, [false, true]).each do |hex, amount, only_values|
        expected = legacy_brightness.call(hex, amount, only_values)
        native = described_class.color_brightness(hex, amount, only_values: only_values)
        actual = Color::CompareHex.new([hex]).brightness(amount, only_values: only_values)
        message = "mismatch for #{hex.inspect} * #{amount.inspect} (only_values: #{only_values})"
        if expected.is_a?(String)
          expect(native).to eq(expected), message unless native.nil?
          expect(actual).to eq(expected), message
          expect(actual.encoding).to eq(expected.encoding), message
        else
          expect(native).to be_nil, message
          expect(actual).to equal(expected), message
        end
      end
    end

    it "returns nil from the native function for inputs outside the strict #rrggbb domain" do
      expect(ForemNative::Native.color_brightness("#ccddee", 0.5, false)).to eq("#666f77")
      expect(ForemNative::Native.color_brightness("#ccddee\n", 0.5, false)).to be_nil
      expect(ForemNative::Native.color_brightness("#010101", -0.6, false)).to be_nil
      expect(ForemNative::Native.color_brightness("#ffffff", Float::NAN, true)).to be_nil
    end

    it "passes differential equivalence across 1,000 generated hex colors and amounts" do
      srand(424_242)
      rng = Random.new(424_242)
      hex_chars = [*"0".."9", *"a".."f", *"A".."F"]
      noise_chars = hex_chars + ["#", "-", "+", " ", "_", "x", "g", "\n", "é", "🚀"]
      modifiers = Color::CompareHex::ACCENT_MODIFIERS + [0.625, 0.88, 1.35, 0.8, 1, 0, 2]

      1_000.times do |iteration|
        prefix = rng.rand < 0.8 ? "#" : ""
        hex = if rng.rand < 0.85
                prefix + Array.new(6) { hex_chars.sample(random: rng) }.join
              else
                prefix + Array.new(rng.rand(0..8)) { noise_chars.sample(random: rng) }.join
              end
        amount = case rng.rand(4)
                 when 0 then modifiers.sample(random: rng)
                 when 1 then Color::CompareHex::ACCENT_MODIFIERS.sample(random: rng)**rng.rand(-3..3)
                 when 2 then (rng.rand * 4.0) - 0.5
                 else rng.rand(-2..5)
                 end
        only_values = rng.rand < 0.5

        expected = legacy_brightness.call(hex, amount, only_values)
        native = described_class.color_brightness(hex, amount, only_values: only_values)
        message = "iteration #{iteration}: #{hex.inspect} * #{amount.inspect} (only_values: #{only_values})"

        expect(native).to eq(expected), message unless native.nil?
        expect(Color::CompareHex.new([hex]).brightness(amount, only_values: only_values)).to eq(expected), message
      end
    end
  end

  describe ".color_accent" do
    let(:legacy_accent) do
      lambda do |hex, amount|
        Color::CompareHex::ACCENT_MODIFIERS.each do |modifier|
          with_brightness = begin
            rgb = hex.match(/^#?(?<r>..)(?<g>..)(?<b>..)$/).named_captures.to_h do |key, color|
              [key.to_sym, color.hex]
            end
            format("#%<r>02x%<g>02x%<b>02x", rgb.transform_values { |color| (color * (modifier**amount)).round })
          rescue StandardError
            hex
          end
          break with_brightness if with_brightness.size == 7
        end
      end
    end

    it "matches the legacy reference across strict and malformed colors" do
      ["#ccddee", "ccddee", "#000000", "#ffffff", "#123456", "#123456\n", "#éééééé", "#🚀🚀🚀"].each do |hex|
        [1, 0, -1, 0.5, 1.25, 2, Float::INFINITY, Float::NAN].each do |amount|
          expected = legacy_accent.call(hex, amount)
          native = described_class.color_accent(hex, amount)
          expect(native).to eq(expected) unless native.nil?
          expect(Color::CompareHex.new([hex]).accent(amount)).to eq(expected)
        end
      end
    end

    it "passes differential equivalence across 1,000 generated hex colors and amounts" do
      rng = Random.new(424_242)
      hex_chars = [*"0".."9", *"a".."f", *"A".."F"]
      noise_chars = hex_chars + ["#", "-", "+", " ", "_", "x", "g", "\n", "é", "🚀"]

      1_000.times do |iteration|
        prefix = rng.rand < 0.8 ? "#" : ""
        hex = if rng.rand < 0.85
                prefix + Array.new(6) { hex_chars.sample(random: rng) }.join
              else
                prefix + Array.new(rng.rand(0..8)) { noise_chars.sample(random: rng) }.join
              end
        amount = (rng.rand * 4.0) - 0.5
        expected = legacy_accent.call(hex, amount)
        native = described_class.color_accent(hex, amount)
        actual = Color::CompareHex.new([hex]).accent(amount)
        message = "iteration #{iteration}: #{hex.inspect} ** #{amount.inspect}"
        expect(native).to eq(expected), message unless native.nil?
        expect(actual).to eq(expected), message
      end
    end
  end

  describe ".color_opacity" do
    let(:legacy_opacity) do
      lambda do |hex, alpha|
        rgb = hex.match(/^#?(?<r>..)(?<g>..)(?<b>..)$/).named_captures.to_h { |key, color| [key.to_sym, color.hex] }
        format("rgba(%<r>d, %<g>d, %<b>d, %<a>.2f)", rgb.merge(a: alpha))
      end
    end

    let(:edge_hexes) do
      [
        nil, "", "#", "#fff", "#12345", "#1234567", "##12345", "#123456", "123456", "#3B49DF", "#000000",
        "#ffffff", "#-1-1-1", "#0x0x0x", "# 1 2 3", "#12345g", "#123456\n", "\n#123456", "foo\n#123456",
        "#123456\r\n", "#éééééé", "#🚀🚀🚀", "#123456".encode("UTF-16LE"), "#123456".b, :"#123456"
      ]
    end

    let(:edge_alphas) do
      [0.1, 0.0, -0.0, 0.5, 1, 0, -1, 0.29, 0.07, 12.34, -0.1, 0.125, 0.375, 2.675, 1.005, 0.015, 0.025,
       1.0 / 3, 0.001, -0.004, 5e-324, 999_999_999.99, 1e9, 2**31, 2**40, 1e300, -1e300, Float::INFINITY,
       -Float::INFINITY, Float::NAN, Rational(1, 2), "0.5", nil]
    end

    let(:outcome) do
      lambda do |&block|
        block.call
      rescue StandardError => e
        e.class
      end
    end

    it "matches the legacy Ruby reference across edge-case hexes and alphas" do
      edge_hexes.product(edge_alphas).each do |hex, alpha|
        expected = outcome.call { legacy_opacity.call(hex, alpha) }
        native = described_class.color_opacity(hex, alpha)
        actual = outcome.call { Color::CompareHex.new([hex]).opacity(alpha) }
        message = "mismatch for #{hex.inspect} @ #{alpha.inspect}"

        expect(native).to eq(expected), message unless native.nil?
        expect(actual).to eq(expected), message
        expect(actual.encoding).to eq(expected.encoding), message if expected.is_a?(String)
      end
    end

    it "returns nil from the native function for malformed hexes and alphas that need rounding" do
      expect(ForemNative::Native.color_opacity("#123456", 0.5)).to eq("rgba(18, 52, 86, 0.50)")
      expect(ForemNative::Native.color_opacity("#123456", -0.0)).to eq("rgba(18, 52, 86, -0.00)")
      expect(ForemNative::Native.color_opacity("#123456\n", 0.5)).to be_nil
      expect(ForemNative::Native.color_opacity("#123456", 2.675)).to be_nil
      expect(ForemNative::Native.color_opacity("#123456", Float::NAN)).to be_nil
      expect(Color::CompareHex.new(["#123456"]).opacity(2.675)).to eq("rgba(18, 52, 86, 2.68)")
    end

    it "passes differential equivalence across 1,000 generated hex colors and alphas" do
      rng = Random.new(424_242)
      hex_chars = [*"0".."9", *"a".."f", *"A".."F"]
      noise_chars = hex_chars + ["#", "-", "+", " ", "_", "x", "g", "\n", "é", "🚀"]

      1_000.times do |iteration|
        prefix = rng.rand < 0.8 ? "#" : ""
        hex = if rng.rand < 0.85
                prefix + Array.new(6) { hex_chars.sample(random: rng) }.join
              else
                prefix + Array.new(rng.rand(1..8)) { noise_chars.sample(random: rng) }.join
              end
        alpha = case rng.rand(4)
                when 0 then rng.rand(-100..1_000) / 100.0
                when 1 then rng.rand(-999_999_999_999..99_999_999_999) / 100.0
                when 2 then (rng.rand * 4.0) - 1.0
                else rng.rand(-2..5)
                end

        expected = outcome.call { legacy_opacity.call(hex, alpha) }
        native = described_class.color_opacity(hex, alpha)
        message = "iteration #{iteration}: #{hex.inspect} @ #{alpha.inspect}"

        expect(native).to eq(expected), message unless native.nil?
        expect(outcome.call { Color::CompareHex.new([hex]).opacity(alpha) }).to eq(expected), message
      end
    end

    it "agrees with Ruby's %.2f for every hundredth from -20,000.00 to 20,000.00" do
      (-2_000_000..2_000_000).step(7) do |hundredths|
        alpha = hundredths / 100.0
        expect(described_class.color_opacity("#3b49df", alpha)).to eq(legacy_opacity.call("#3b49df", alpha))
      end
    end
  end

  describe ".convert_deeply_nested_links_to_html" do
    let(:legacy_convert_deeply_nested_links_to_html) do
      lambda do |content|
        content.gsub(/^(?: {16,}|\t{4,})[-*+ \d.]* .*$/) do |line|
          line.gsub(/\[([^\]]*)\]\(([^)]*)\)/) { "<a href=\"#{Regexp.last_match(2)}\">#{Regexp.last_match(1)}</a>" }
        end
      end
    end

    let(:parser) { MarkdownProcessor::Parser.new("") }
    let(:deep) { " " * 16 }

    let(:edge_cases) do
      [
        "", "\n", "\r\n", "[a](b)", "- [a](b)", "#{' ' * 15}- [a](b)", "#{deep}- [a](b)", "#{deep}x [a](b)",
        "#{deep}-[a](b)", "#{deep} [a](b)", "#{deep}1.2 [a](b)", "#{deep}٣ [a](b)", "\t\t\t- [a](b)",
        "\t\t\t\t- [a](b)", "\t\t\t\t\t* [a](b)", "\t\t\t\tx [a](b)", "\t\t\t\t \t[a](b)", "x#{deep}- [a](b)",
        "#{deep}- [a [b](c)", "#{deep}- [a] [b](c)", "#{deep}- [](  )", "#{deep}- [a](b(c))", "#{deep}- [a](b",
        "#{deep}- [a]](b)", "#{deep}- [[a]](b)", "#{deep}- [a\n](b)", "#{deep}- [a](b)\r\n#{deep}+ [c](d)\r\n",
        "#{deep}- [日本](🚀) é\n[x](y)\n#{deep}- [x](y)", "#{deep}- [a](b)\n\n\n", "\n\n#{deep}- [a](b)",
        "#{deep}- #{'[' * 50}](b)#{')' * 5}"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_convert_deeply_nested_links_to_html.call(input)
        expect(described_class.convert_deeply_nested_links_to_html(input)).to eq(expected), input.inspect
        expect(parser.convert_deeply_nested_links_to_html(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid byte sequences so the parser keeps Ruby semantics" do
      input = "#{deep}- [a](b)"
      expected = "#{deep}- <a href=\"b\">a</a>"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.convert_deeply_nested_links_to_html(other)).to be_nil
        result = parser.convert_deeply_nested_links_to_html(other)
        expect(result).to eq(expected)
        expect(result.encoding).to eq(other.encoding)
      end

      expect(ForemNative::Native.convert_deeply_nested_links_to_html("#{input}\xFF")).to be_nil
      expect { parser.convert_deeply_nested_links_to_html("#{input}\xFF") }
        .to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String whether or not anything was converted" do
      ["#{deep}- [a](b)".freeze, "- [a](b)\n    - [c](d)".freeze].each do |input|
        result = described_class.convert_deeply_nested_links_to_html(input)

        expect(result).to eq(legacy_convert_deeply_nested_links_to_html.call(input))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated nested-list Markdown inputs" do
      rng = Random.new(424_242)
      indents = ["", " ", "  ", " " * 4, " " * 15, " " * 16, " " * 17, " " * 20, "\t" * 3, "\t" * 4, "\t" * 5,
                 "\t\t\t\t ", " \t\t\t\t"]
      markers = ["", "-", "*", "+", "1.", "10.", "-.", " ", "  ", "x", "٣", "#"]
      tokens = ["[", "]", "(", ")", "[a](b)", "[DEV](https://dev.to)", "[a [b](c)", "](", " ", "  ", "\t", "\r",
                "word", "é", "🚀", "日本", "`", "\\|", "<", "\"", "-", "1"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..6)) do
          indents.sample(random: rng) + markers.sample(random: rng) +
            (rng.rand < 0.8 ? " " : "") +
            Array.new(rng.rand(0..12)) { tokens.sample(random: rng) }.join
        end.join(rng.rand < 0.2 ? "\r\n" : "\n")
        sample << "\n" if rng.rand < 0.3

        expected = legacy_convert_deeply_nested_links_to_html.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.convert_deeply_nested_links_to_html(sample)).to eq(expected), message
        expect(parser.convert_deeply_nested_links_to_html(sample)).to eq(expected), message
      end
    end
  end

  describe ".escape_liquid_tags_in_codeblock" do
    let(:legacy_escape_liquid_tags_in_codeblock) do
      lambda do |content|
        boundary = /(?:\r\n|\r(?!\n)|\n)(?>(?:[ ]{0,3}>[ \t]?)*)(?:[ \t]*+(?:\r|\n)|[ ]{0,3}(?:`{3,}|~{3,}))/
        span_char = /(?:(?!#{boundary}).)/m
        regex = /([[:space:]]*(`{3,}|~{3,}))[\s\S]*?\2|`{2}#{span_char}+?`{2}|`{1}#{span_char}+?`{1}/m
        content.gsub(regex) do |codeblock|
          codeblock.gsub!("{% endraw %}", "{----% endraw %----}")
          codeblock.gsub!("{% raw %}", "{----% raw %----}")
          if codeblock.match?(/[[:space:]]*`{3,}/)
            "\n{% raw %}\n#{codeblock}\n{% endraw %}\n"
          else
            "{% raw %}#{codeblock}{% endraw %}"
          end
        end
      end
    end

    let(:parser) { MarkdownProcessor::Parser.new("") }

    let(:edge_cases) do
      [
        "", "\n", "plain text", "a ` b", "`", "``", "```", "````", "`````", "``````", "`a`", "``a`", "``a``",
        "`a```b`", "````a```", "~~", "~~~", "~~~a", "~~~a~~~", "~~~~a~~~", "~~~\nx\n~~~", "  ```a", " \t```a```",
        "a\n```js\n{{ x }}\n```\nb", "```\r\ncode\r\n```\r\n", " 　 ```x```", "​```x```",
        "᠎```x```", "﻿`x`", "`é` and `日本` 🚀", "`\n`", "{% raw %}`{% raw %}x{% endraw %}`",
        "```\n{% raw %}some text{% endraw %}\n```", "``{% raw %}some text{% endraw %}``", "`{% endraw %}`",
        "`{% raw {% raw %}%}`", "~~~\n{% endraw %}{% raw %}\n~~~", "#{' ' * 500}```x", "~~~~#{" 　~~ x\t" * 50}",
        "a ` b\n\n```go\nx\n```\n", "a ` b\n \t\n`c`", "a ``b\r\n\r\nc`` d", "a `b\nc` d", "``a`\n\nb`",
        "`a\n b`", "a `\n\n`", "`\n\n\n`", "a ` b\r\r`c`", "a ` b\r \t\r`c`", "a ` b\n\r`c`", "a ` b\r \n`c`",
        "a `b\r\nc` d", "a `b\rc` d", "a ` b\n```go\nx\n```\n", "a ` b\n   ```go\nx\n   ```\n",
        "a ` b\n    ```go\nx\n    ```\n", "a ` b\n\t```go\nx\n\t```\n", "a ` b\n~~~go\nx\n~~~\n",
        "> a ` b\n>\n> `c`", "> > a ` b\n> > \t\n> > `c`", "> a `b\n> c` d", "> a ` b\n> ```go\n> x\n> ```\n",
        "> a ` b\n>    ```go\n> x\n>    ```\n", "> a ` b\n>     ```go\n> x\n>     ```\n",
        "> a ` b\n>\t```go\n> x\n>\t```\n", "a `foo\n    >\nbar` b", "a ` b\n## Heading\n```go\nx\n```\n",
        "a ` b\n---\n```go\nx\n```\n", "``a`\n```go\nx\n```\n", "a `` b\n```go\nx\n```\n"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_escape_liquid_tags_in_codeblock.call(input)
        expect(described_class.escape_liquid_tags_in_codeblock(input)).to eq(expected), input.inspect
        expect(parser.escape_liquid_tags_in_codeblock(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid byte sequences so the parser keeps Ruby semantics" do
      input = "a `{% raw %}` b"
      expected = "a {% raw %}`{----% raw %----}`{% endraw %} b"
      # A stray backtick before a blank line or fence opener must not pair on the Ruby fallback either.
      stray = "a ` b\n\n`{% raw %}` c"
      stray_expected = "a ` b\n\n{% raw %}`{----% raw %----}`{% endraw %} c"
      stray_cr = "a ` b\r\r`{% raw %}` c"
      stray_cr_expected = "a ` b\r\r{% raw %}`{----% raw %----}`{% endraw %} c"
      stray_fence = "a ` b\n```go\n{% raw %}\n```\n"
      stray_fence_expected = "a ` b\n{% raw %}\n\n```go\n{----% raw %----}\n```\n{% endraw %}\n\n"

      {
        input => expected,
        stray => stray_expected,
        stray_cr => stray_cr_expected,
        stray_fence => stray_fence_expected
      }.each do |sample, sample_expected|
        [sample.b, sample.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(sample)].each do |other|
          expect(described_class.escape_liquid_tags_in_codeblock(other)).to be_nil
          result = parser.escape_liquid_tags_in_codeblock(other)
          expect(result).to eq(sample_expected)
          expect(result.encoding).to eq(other.encoding)
        end
      end

      expect(ForemNative::Native.escape_liquid_tags_in_codeblock("#{input}\xFF")).to be_nil
      expect { parser.escape_liquid_tags_in_codeblock("#{input}\xFF") }
        .to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String whether or not anything was escaped" do
      ["a `b` c".freeze, "no code here".freeze].each do |input|
        result = described_class.escape_liquid_tags_in_codeblock(input)

        expect(result).to eq(legacy_escape_liquid_tags_in_codeblock.call(input))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated code-heavy Markdown inputs" do
      rng = Random.new(424_242)
      tokens = ["`", "``", "```", "````", "`````", "~", "~~", "~~~", "~~~~", " ", "  ", "   ", "    ", "\t",
                "\n", "\r\n", "\r", "\r\r", "\n\r", " ", "　", " ", "​", "\u0085", "word", "x", "é", "🚀", "日本",
                "{% raw %}", "{% endraw %}", "{%", "%}", "{{ x }}", "{% tag %}", "```ruby\n", "~~~js\n",
                "\\", "|", "#", ">", "> ", "   >", "    >", ">\n", "\n\n", "\n \n"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..40)) { tokens.sample(random: rng) }.join

        expected = legacy_escape_liquid_tags_in_codeblock.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.escape_liquid_tags_in_codeblock(sample)).to eq(expected), message
        expect(parser.escape_liquid_tags_in_codeblock(sample)).to eq(expected), message
      end
    end
  end

  describe ".convert_escaped_pipes_outside_codeblocks" do
    let(:legacy_convert_escaped_pipes_outside_codeblocks) do
      lambda do |content|
        placeholder = "\x00FOREM_ESC_PIPE\x00"
        current_fence_marker = nil

        content.each_line.map do |line|
          if current_fence_marker
            fence_char = current_fence_marker[0]
            closing = /^\s*#{Regexp.escape(fence_char)}{#{current_fence_marker.length},}\s*$/
            current_fence_marker = nil if line.match?(closing)
            next line
          end

          opening_marker = line[/^\s*((`{3,}|~{3,}))/i, 1]
          if opening_marker
            current_fence_marker = opening_marker
            next line
          end

          line.gsub!(/(`+)([^`\n]*?(?:`(?!\1)[^`\n]*?)*)\1/) { |span| span.gsub('\|') { placeholder } }
          line.gsub!(/(?<!\\)\\\|/, "&#124;")
          line.gsub!(placeholder) { '\|' }
          line
        end.join
      end
    end

    let(:parser) { MarkdownProcessor::Parser.new("") }

    let(:edge_cases) do
      [
        "\\|", "a\\|b", "| a\\|b | c\\|d |\n", "leave \\\\|alone", "\\\\\\|", "\\|\\|", "`a\\|b` c\\|d",
        "`` a\\|b `` x\\|y", "``a`\\|", "`a``b\\|`", "``a`b\\|``", "`\\|", "`\\|\n\\|`", "```\na\\|b\n```\nc\\|d",
        "~~~\na\\|b\n~~~~\nc\\|d", "````\n```\na\\|b\n````\n\\|", "  ```js\n\\|\n  ```  \r\n\\|", "~~~\n\\|\n```\n\\|",
        "\t\v```\n\\|\n\f```\n\\|", "``` x\n\\|\n``` x\n\\|", "\\|\r\n`\\|`\r\n", "é\\|🚀 `日本\\|`",
        "\x00FOREM_ESC_PIPE\x00 \\|", "#{'`' * 300}\\|", "`x` #{'\\|' * 200}"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_convert_escaped_pipes_outside_codeblocks.call(input.dup)
        expect(described_class.convert_escaped_pipes_outside_codeblocks(input)).to eq(expected), input.inspect
        expect(parser.convert_escaped_pipes_outside_codeblocks(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid byte sequences so the parser keeps Ruby semantics" do
      input = "a\\|b `c\\|d`"
      expected = "a&#124;b `c\\|d`"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.convert_escaped_pipes_outside_codeblocks(other)).to be_nil
        expect(parser.convert_escaped_pipes_outside_codeblocks(other)).to eq(expected)
      end

      expect(ForemNative::Native.convert_escaped_pipes_outside_codeblocks("#{input}\xFF")).to be_nil
      expect { parser.convert_escaped_pipes_outside_codeblocks("#{input}\xFF") }
        .to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String whether or not anything was converted" do
      ["a\\|b".freeze, "`a\\|b`".freeze].each do |input|
        result = described_class.convert_escaped_pipes_outside_codeblocks(input)

        expect(result).to eq(legacy_convert_escaped_pipes_outside_codeblocks.call(input.dup))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated table and code-heavy Markdown inputs" do
      rng = Random.new(424_242)
      tokens = ["`", "``", "```", "````", "~", "~~", "~~~", "~~~~", "\\|", "\\|", "\\", "|", "\\\\|", " ", "\t", "\v",
                "\n", "\r\n", "a", "word", "é", "🚀", "日本", "\x00FOREM_ESC_PIPE\x00", "```js\n", "~~~\n", "  ```", "| "]

      1_000.times do |iteration|
        sample = "\\|#{Array.new(rng.rand(1..40)) { tokens.sample(random: rng) }.join}"

        expected = legacy_convert_escaped_pipes_outside_codeblocks.call(sample.dup)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.convert_escaped_pipes_outside_codeblocks(sample)).to eq(expected), message
        expect(parser.convert_escaped_pipes_outside_codeblocks(sample)).to eq(expected), message
      end
    end
  end

  describe ".fixer_convert_new_lines" do
    let(:legacy_convert_new_lines) { ->(markdown) { markdown.gsub("\r\n", "\n") } }
    let(:fixer) { MarkdownProcessor::Fixer::Base }

    let(:edge_cases) do
      ["", "plain LF\ntext", "lone CR\r", "\r\n", "\r\r\n", "a\r\nb\r\nc", "🚀\r\n日本\né\rX"]
    end

    it "matches Ruby's gsub across line ending and Unicode edge cases" do
      edge_cases.each do |input|
        expected = legacy_convert_new_lines.call(input)
        expect(described_class.fixer_convert_new_lines(input)).to eq(expected), input.inspect
        expect(fixer.convert_new_lines(input)).to eq(expected), input.inspect
      end
      expect(described_class.fixer_convert_new_lines(nil)).to be_nil
      expect { fixer.convert_new_lines(nil) }.to raise_error(NoMethodError)
    end

    it "declines unsupported encodings, String subclasses, and invalid bytes" do
      input = "one\r\ntwo"
      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.fixer_convert_new_lines(other)).to be_nil
        result = fixer.convert_new_lines(other)
        expect(result).to eq(legacy_convert_new_lines.call(other))
        expect(result.encoding).to eq(other.encoding)
      end

      invalid = "one\r\ntwo\xFF"
      expect(ForemNative::Native.fixer_convert_new_lines(invalid)).to be_nil
      expect(fixer.convert_new_lines(invalid)).to eq(legacy_convert_new_lines.call(invalid))
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["word", "\r\n", "\n", "\r", "🚀", "日本", "é", " ", "```ruby", "\t"]

      1_000.times do |iteration|
        input = Array.new(rng.rand(0..100)) { tokens.sample(random: rng) }.join.force_encoding(Encoding::UTF_8)
        expected = legacy_convert_new_lines.call(input)
        message = "iteration #{iteration}: #{input.inspect}"
        expect(described_class.fixer_convert_new_lines(input)).to eq(expected), message
        expect(fixer.convert_new_lines(input)).to eq(expected), message
      end
    end
  end

  describe ".fixer_add_quotes_to_section" do
    let(:legacy_add_quotes_to_section) do
      lambda do |markdown, section|
        markdown.sub(/-{3}.*?-{3}/m) do |front_matter|
          front_matter.gsub(/#{section}: ?(?<content>.*?)(\r\n|\n)/m) do |target|
            captured_text = Regexp.last_match("content")
            if captured_text.scan(/(^".*"$|^'.*'$)/).empty?
              "#{section}: \"#{captured_text.gsub(/(?<!\\)"/, '\\"')}\"\n"
            else
              target
            end
          end
        end
      end
    end

    let(:fixer) { MarkdownProcessor::Fixer::Base }

    let(:edge_cases) do
      [
        "", "no front matter", "---\ntitle: Hello\n---\nbody", "---\ntitle: a \"b\" \\\"c\\\"\n---",
        "---\ntitle: \"Hi\"\r\ndescription: 'x'\n---", "---\ntitle: \"\n---", "---\ntitle: '\n---",
        "---\ntitle: \"x'\n---", "---\r\ntitle:Hi\r\n---", "---\ntitle:\n---", "---\ntitle: \n---",
        "---\ntitle:  two\n---", "---\ntitle: a\rb\r\r\n---", "---\nsubtitle: a\ntitle: b\n---\ntitle: c\n",
        "---\ntitletitle: x\n---", "---\ntitle x\n---", "---title: x---\n", "---\ntitle: x ---\ntitle: y\n",
        "intro ----\ntitle: x\n---", "-----title: x\n", "------\ntitle: x\n---",
        "---\ntitle: 日本語 \"🎉\"\n---", "---\ndescription: it's \"great\"\ntitle: 'ok'\n---\n# Heading\n"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      sections = %w[title description]
      edge_cases.each do |input|
        sections.each do |section|
          expected = legacy_add_quotes_to_section.call(input, section)
          message = "#{section}: #{input.inspect}"
          expect(described_class.fixer_add_quotes_to_section(input, section)).to eq(expected), message
          expect(fixer.add_quotes_to_section(input, section: section)).to eq(expected), message
        end
      end
    end

    it "declines non-UTF-8, String subclasses, invalid bytes, and non-word sections so Fixer keeps Ruby semantics" do
      input = "---\ntitle: a \"b\"\n---"
      expected = "---\ntitle: \"a \\\"b\\\"\"\n---"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.fixer_add_quotes_to_section(other, "title")).to be_nil
        expect(fixer.add_quotes_to_section(other, section: "title")).to eq(expected)
      end

      expect(described_class.fixer_add_quotes_to_section(input, "ti.le")).to be_nil
      expect(fixer.add_quotes_to_section(input, section: "ti.le"))
        .to eq(legacy_add_quotes_to_section.call(input, "ti.le"))
      expect(ForemNative::Native.fixer_add_quotes_to_section("#{input}\xFF", "title")).to be_nil
      expect { fixer.add_quotes_to_section("#{input}\xFF", section: "title") }
        .to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String whether or not anything was quoted" do
      ["---\ntitle: \"a\"\n---".freeze, "---\ntitle: a\n---".freeze].each do |input|
        result = described_class.fixer_add_quotes_to_section(input, "title")

        expect(result).to eq(legacy_add_quotes_to_section.call(input, "title"))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated front matter inputs" do
      rng = Random.new(424_242)
      tokens = ["---", "---\n", "-", "--", "\n", "\r\n", "\r", "title", "title:", "title: ", "description: ", ":", " ",
                "\"", "'", "\\", "\\\"", "sub", "a", "word", "é", "🚀", "日本", "\ntitle: ", "\ndescription:"]

      1_000.times do |iteration|
        sample = "---\n#{Array.new(rng.rand(1..40)) { tokens.sample(random: rng) }.join}"
        section = rng.rand(2).zero? ? "title" : "description"

        expected = legacy_add_quotes_to_section.call(sample, section)
        message = "iteration #{iteration} (#{section}): #{sample.inspect}"
        expect(described_class.fixer_add_quotes_to_section(sample, section)).to eq(expected), message
        expect(fixer.add_quotes_to_section(sample, section: section)).to eq(expected), message
      end
    end
  end

  describe ".fixer_split_tags" do
    let(:legacy_split_tags) do
      lambda do |markdown|
        markdown.gsub(/\ntags:.*\n/) do |tags|
          tags.split(" #").join(",").delete("#").gsub(":,", ": ")
        end
      end
    end

    let(:fixer) { MarkdownProcessor::Fixer::Base }

    let(:edge_cases) do
      [
        "", "no tags", "tags: #a #b\n", "x\ntags: #a #b", "---\ntags: #a #b #c\n---", "---\ntags: a, b\n---",
        "---\ntags:#a#b\n", "x\ntags: # #a ##b\n", "x\ntags::# a\n", "x\ntags: #\n", "x\ntags:\n",
        "\ntags: #a\ntags: #b\n\ntags: #c\n", "x\r\ntags: #日本 #🚀\r\nbody #x\n", "\nTags: #a\n",
        "---\ntitle: Hi\ntags: #ruby #rails\n---\n# Heading\n\ntags: #not #front #matter\n"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_split_tags.call(input)
        expect(described_class.fixer_split_tags(input)).to eq(expected), input.inspect
        expect(fixer.split_tags(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid bytes so Fixer keeps Ruby semantics" do
      input = "x\ntags: #a #b\n"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.fixer_split_tags(other)).to be_nil
        expect(fixer.split_tags(other)).to eq("x\ntags: a,b\n")
      end

      expect(ForemNative::Native.fixer_split_tags("#{input}\xFF")).to be_nil
      expect { fixer.split_tags("#{input}\xFF") }.to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String whether or not anything was split" do
      ["no tags".freeze, "x\ntags: #a\n".freeze].each do |input|
        result = described_class.fixer_split_tags(input)

        expect(result).to eq(legacy_split_tags.call(input))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["\ntags:", "\ntags: ", "tags:", "\n", "\r\n", "\r", " ", "#", " #", "##", ",", ":", ":,", "a",
                "ruby", "é", "🚀", "日本", "---\n", "\nTags:"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..40)) { tokens.sample(random: rng) }.join

        expected = legacy_split_tags.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.fixer_split_tags(sample)).to eq(expected), message
        expect(fixer.split_tags(sample)).to eq(expected), message
      end
    end
  end

  describe ".fixer_lowercase_published" do
    let(:legacy_lowercase_published) do
      lambda do |markdown|
        markdown.gsub(/-{3}.*?-{3}/m) do |front_matter|
          front_matter.gsub(/^published: /i, "published: ")
        end
      end
    end

    let(:fixer) { MarkdownProcessor::Fixer::Base }

    let(:edge_cases) do
      [
        "", "no front matter", "---\nPublished: true\nPUBLISHED: false\n---\nPublished: x\n",
        "---\na: 1\n---\n\n---\nPuBlIsHeD: y\n---", "---\nPublished: ---", "---Published: x\n---",
        "--- Published: x\n---", "---\n Published: x\n---", "---\nPublished:x\n---", "---\nPublished : x\n---",
        "---\npublished: x\n---", "---\nPubli---shed: x\n", "---\nPublished:---", "---\r\nx\rPublished: x\n---",
        "-----\nPublished: x", "------\nPublished: x\n---", "---\r\nPublished: x\r\n---",
        "---\nPubliſhed: 日本\nPUBLIſHED: 🎉\n---", "---\nPubliſshed: x\nPublishéd: y\n---"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_lowercase_published.call(input)
        expect(described_class.fixer_lowercase_published(input)).to eq(expected), input.inspect
        expect(fixer.lowercase_published(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid bytes so Fixer keeps Ruby semantics" do
      input = "---\nPublished: true\n---"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.fixer_lowercase_published(other)).to be_nil
        expect(fixer.lowercase_published(other)).to eq("---\npublished: true\n---")
      end

      expect(ForemNative::Native.fixer_lowercase_published("#{input}\xFF")).to be_nil
      expect { fixer.lowercase_published("#{input}\xFF") }.to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String whether or not anything was lowercased" do
      ["---\npublished: x\n---".freeze, "---\nPublished: x\n---".freeze].each do |input|
        result = described_class.fixer_lowercase_published(input)

        expect(result).to eq(legacy_lowercase_published.call(input))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["---", "---\n", "\n---", "--", "-", "\n", "\r\n", "\r", " ", "\nPublished: ", "published: ",
                "Published: ", "PUBLISHED: ", "pUbLiShEd: ", "Publiſhed: ", "publi", "shed: ", "Published:",
                "published", ": ", "true", "é", "🚀", "日本"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..40)) { tokens.sample(random: rng) }.join

        expected = legacy_lowercase_published.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.fixer_lowercase_published(sample)).to eq(expected), message
        expect(fixer.lowercase_published(sample)).to eq(expected), message
      end
    end
  end

  describe ".fixer_underscores_in_usernames" do
    let(:legacy_underscores_in_usernames) do
      lambda do |markdown|
        regexp = /(?<!`)@_\w+_/
        next markdown unless markdown.match?(regexp)

        traverser = MarkdownProcessor::Traverser.new(markdown)
        traverser.each do |line|
          next if traverser.in_codeblock?

          line.scan(regexp).each { |to_escape| line.sub!(to_escape, to_escape.gsub("_", "\\_")) }
        end.join
      end
    end

    let(:fixer) { MarkdownProcessor::Fixer::Base }

    let(:edge_cases) do
      [
        "", "@_xy_", "@_x_y_", "@__", "@___", "@_a", "@_a_b", "_make this cursive_", "a@_b_c@_d_", "@_a_@_b_",
        "@@_a_", "`@_a_`", "`@_a_ @_a_", "x`@_a_b_ @_a_", "@_a_\r\n@_b_", "@_é_ @_aé_x_", "日本 @_🎉_ @_日_本_",
        "@_dev_\n```ruby\n@_in_code_\n```\n@_out_\n", "``` @_fence_\n@_in_\n```\n", "```@_fence_\n@_in_\n```\n",
        "```\n@_open_forever_\n", "``` ```\n@_a_\n", "\n\n@_a_\n\n", "@_a_\r@_b_"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_underscores_in_usernames.call(input)
        expect(described_class.fixer_underscores_in_usernames(input)).to eq(expected), input.inspect
        expect(fixer.underscores_in_usernames(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid bytes so Fixer keeps Ruby semantics" do
      input = "@_dev_ `@_code_`"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.fixer_underscores_in_usernames(other)).to be_nil
        expect(fixer.underscores_in_usernames(other)).to eq("@\\_dev\\_ `@_code_`")
      end

      expect(ForemNative::Native.fixer_underscores_in_usernames("#{input}\xFF")).to be_nil
      expect { fixer.underscores_in_usernames("#{input}\xFF") }.to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns the input itself when nothing is escaped, like the legacy early return" do
      input = "no usernames".freeze

      expect(described_class.fixer_underscores_in_usernames(input)).to equal(input)
      expect(legacy_underscores_in_usernames.call(input)).to equal(input)
    end

    it "returns a new mutable UTF-8 String when a username is escaped" do
      input = "@_dev_".freeze
      result = described_class.fixer_underscores_in_usernames(input)

      expect(result).to eq(legacy_underscores_in_usernames.call(input))
      expect(result).not_to be_frozen
      expect(result.encoding).to eq(Encoding::UTF_8)
      expect { result << "!" }.not_to(change { input })
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["@_", "@", "_", "__", "a", "Z9", "dev", "`", "```", "```ruby", "\n", "\r\n", "\r", " ", "@_dev_",
                "@_x_y_", "`@_a_", "\\", "-", "é", "🚀", "日本"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..40)) { tokens.sample(random: rng) }.join

        expected = legacy_underscores_in_usernames.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.fixer_underscores_in_usernames(sample)).to eq(expected), message
        expect(fixer.underscores_in_usernames(sample)).to eq(expected), message
      end
    end
  end

  describe ".convert_code_tags_to_triple_backticks" do
    let(:legacy_convert_code_tags_to_triple_backticks) do
      lambda do |content|
        next content unless /^<code>$/.match?(content)
        next content if content.include?("<code>") && content.include?("<pre>")

        content.gsub(%r{^</?code>$}, "\n```\n")
      end
    end

    let(:parser) { MarkdownProcessor::Parser.new("") }

    let(:edge_cases) do
      [
        "", "<code>", "</code>", "<code></code>", "<code>\n</code>", "a<code>\n</code>", "x\n<code>\r\n</code>\n",
        "<code>\r</code>", "\r\n<code>\r\n<code>\n</code>\r\n", "<code>\nhi\n</code>\n</code>x\n<pre>z",
        "<pre>\n<code>\n code \n</code>\n</pre>", "<code>\n<PRE>\n</code>", "\n<code>\n\n</code>\n",
        "\n</code>\n<code>\n", "é\n<code>\n日本\n</code>", "<code>\n</CODE>\n<code >\n<//code>\n</code>",
        "🚀<code>\n<code>🚀\n<code>\n", "inline <code>x</code> only\n"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_convert_code_tags_to_triple_backticks.call(input)
        expect(described_class.convert_code_tags_to_triple_backticks(input)).to eq(expected), input.inspect
        expect(parser.convert_code_tags_to_triple_backticks(input)).to eq(expected), input.inspect
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid bytes so the parser keeps Ruby semantics" do
      input = "<code>\nx\n</code>"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.convert_code_tags_to_triple_backticks(other)).to be_nil
        expect(parser.convert_code_tags_to_triple_backticks(other)).to eq("\n```\n\nx\n\n```\n")
      end

      expect(ForemNative::Native.convert_code_tags_to_triple_backticks("#{input}\xFF")).to be_nil
      expect { parser.convert_code_tags_to_triple_backticks("#{input}\xFF") }
        .to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns the input itself when nothing is converted, like the legacy early returns" do
      ["no code tags".freeze, "<pre>\n<code>\n</code>".freeze].each do |input|
        expect(described_class.convert_code_tags_to_triple_backticks(input)).to equal(input)
        expect(legacy_convert_code_tags_to_triple_backticks.call(input)).to equal(input)
      end
    end

    it "returns a new mutable UTF-8 String when code tags are converted" do
      input = "<code>\nx\n</code>".freeze
      result = described_class.convert_code_tags_to_triple_backticks(input)

      expect(result).to eq(legacy_convert_code_tags_to_triple_backticks.call(input))
      expect(result).not_to be_frozen
      expect(result.encoding).to eq(Encoding::UTF_8)
      expect { result << "!" }.not_to(change { input })
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["<code>", "</code>", "<code>\n", "\n</code>", "<pre>", "</pre>", "<", ">", "/", "code", "<code",
                "\n", "\r\n", "\r", " ", "x", "```", "é", "🚀", "日本"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..30)) { tokens.sample(random: rng) }.join

        expected = legacy_convert_code_tags_to_triple_backticks.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.convert_code_tags_to_triple_backticks(sample)).to eq(expected), message
        expect(parser.convert_code_tags_to_triple_backticks(sample)).to eq(expected), message
      end
    end
  end

  describe ".markdown_xss_attempt" do
    let(:legacy_markdown_xss_attempt) do
      lambda do |markdown|
        markdown.gsub(MarkdownProcessor::Parser::CODE_BLOCKS_REGEX, "")
          .match?(Regexp.union(MarkdownProcessor::Parser::BAD_XSS_REGEX))
      end
    end

    let(:parser) { MarkdownProcessor::Parser.new("") }

    let(:edge_cases) do
      [
        "", "plain text", "src='data", "src=\"&\"", "SRC='DATA", "src='DatA:text/html;base64:xxxx'", "src= 'data",
        "src='dat", "src=`data", "src=", "rc='data", "ſrc='data", "ſRC=\"&", "srcſ='data", "data:text/html,",
        "DATA:TEXT/HTML;", "data:text/html", "data:text/html ,", "```const data = 'data:text/html';```",
        "```\n src='data \n```", "`` src='data ``", "` src='data `", "~~~\n src='data \n~~~",
        "```\n  code block 1\n```\n\nsrc='data\n\n```\n  code block 2\n```\n", "sr`x`c='data", "src=``x``'data",
        "src=~~~x~~~\"&", "data:```x```text/html;", "````src='data````", "````src='data", "~~src='data~~",
        "~~~~src='data~~~", "``` x `` src='data", "`` x ` src='data `", "`unclosed src='data", "ſ`x`rc='data",
        "`ſ`rc='data", "日本語 src='データ", "😀src='data😀", "\r\n`x`\r\nsrc='&"
      ]
    end

    def expect_parser_check(parser, input, expected, message)
      if expected
        expect { parser.catch_xss_attempts(input) }.to raise_error(ArgumentError), message
      else
        expect { parser.catch_xss_attempts(input) }.not_to raise_error, message
      end
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_markdown_xss_attempt.call(input)
        expect(described_class.markdown_xss_attempt(input)).to eq(expected), input.inspect
        expect_parser_check(parser, input, expected, input.inspect)
      end
    end

    it "declines non-UTF-8, String subclasses, and invalid bytes so the parser keeps Ruby semantics" do
      input = "src='data"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.markdown_xss_attempt(other)).to be_nil
        expect { parser.catch_xss_attempts(other) }.to raise_error(ArgumentError)
      end
      expect { parser.catch_xss_attempts("`#{input}`".b) }.not_to raise_error

      expect(ForemNative::Native.markdown_xss_attempt("plain\xFF")).to be_nil
      expect { parser.catch_xss_attempts("plain\xFF") }.to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["src='data", "SrC=\"&", "ſrc='", "data:text/html,", "DATA:TEXT/HTML;", "src", "ſ", "rc", "=", "'",
                "\"", "data", "&", ":", "text/html", ";", "`", "``", "```", "~~~", " ", "\n", "\r\n", "x", "é",
                "🚀", "日本"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..30)) { tokens.sample(random: rng) }.join

        expected = legacy_markdown_xss_attempt.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.markdown_xss_attempt(sample)).to eq(expected), message
        expect_parser_check(parser, sample, expected, message)
      end
    end
  end

  describe ".strip_default_image_alt_text" do
    let(:legacy_strip_default_image_alt_text) do
      ->(content) { content.gsub(/!\[Image Description\]/i, "![ ]") }
    end

    let(:parsed_content) do
      ->(content) { MarkdownProcessor::Parser.new(content).instance_variable_get(:@content) }
    end

    let(:edge_cases) do
      [
        "", "![", "![Image Description](x.png)", "![image description]", "![IMAGE DESCRIPTION]![Image Description]",
        "!![Image Description]", "![Image Description", "![Image  Description]", "![Image Deſcription](a)",
        "![Image DeſſCription]", "![ Image Description]", "!\\[Image Description]", "日本![iMaGe dEsCrIpTiOn]🚀",
        "![Image Description]]", "[![Image Description](a)](b)", "![Image Descriptions]", "![Image\nDescription]",
        "![Image Descriptioñ]", "![ImageKescription]", "![İmage Description]", "![ımage Description]",
        "x\r\n![Image Description](a)\r\n![alt](b)\n"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      edge_cases.each do |input|
        expected = legacy_strip_default_image_alt_text.call(input)
        expect(described_class.strip_default_image_alt_text(input)).to eq(expected), input.inspect
        expect(parsed_content.call(input)).to eq(expected), input.inspect
      end
    end

    it "treats a nil body as empty like the legacy initializer" do
      expect(parsed_content.call(nil)).to eq("")
    end

    it "declines non-UTF-8, String subclasses, and invalid bytes so the parser keeps Ruby semantics" do
      input = "![Image Description](x)"

      [input.b, input.dup.force_encoding(Encoding::US_ASCII), ActiveSupport::SafeBuffer.new(input)].each do |other|
        expect(described_class.strip_default_image_alt_text(other)).to be_nil
        expect(parsed_content.call(other)).to eq("![ ](x)")
      end

      expect(ForemNative::Native.strip_default_image_alt_text("#{input}\xFF")).to be_nil
      expect { MarkdownProcessor::Parser.new("#{input}\xFF") }.to raise_error(ArgumentError, /invalid byte sequence/)
    end

    it "returns a new mutable UTF-8 String, like gsub, whether or not anything matched" do
      ["no default alt text".freeze, "![Image Description](x)".freeze].each do |input|
        result = described_class.strip_default_image_alt_text(input)

        expect(result).to eq(legacy_strip_default_image_alt_text.call(input))
        expect(result).not_to equal(input)
        expect(result).not_to be_frozen
        expect(result.encoding).to eq(Encoding::UTF_8)
        expect { result << "!" }.not_to(change { input })
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["![", "!", "[", "]", "![Image Description]", "Image", "image", "IMAGE", "iMaGe", " ", "Description",
                "DESCRIPTION", "Deſcription", "Descriptio", "description]", "ſ", "s", "S", "(x)", "\n", "\r\n",
                "é", "🚀", "日本", "Image Description]"]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..30)) { tokens.sample(random: rng) }.join

        expected = legacy_strip_default_image_alt_text.call(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(described_class.strip_default_image_alt_text(sample)).to eq(expected), message
        expect(parsed_content.call(sample)).to eq(expected), message
      end
    end
  end

  describe ".cloudflare_image_url" do
    let(:legacy_cloudflare_image_url) do
      lambda do |domain, directory, width, height, fit, img_src, src|
        template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
        options = { width: width, height: height, fit: fit, gravity: "auto" }
        options[:format] = "auto" unless img_src&.match?(/\.(gif|webp)(\?.*)?$/i)
        template.expand(domain: domain, directory: directory, options: options, src: src).to_s
      end
    end

    let(:domain) { "images.example.com" }

    let(:optimizer_cloudflare) do
      lambda do |img_src, **kwargs|
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(domain)
        Images::Optimizer.cloudflare(img_src, **kwargs)
      end
    end

    let(:edge_cases) do
      [
        nil, "", "https://i.imgur.com/fKYKgo4.png", "https://x.com/a.gif", "https://x.com/a.GIF?w=1", "a.webp",
        "https://x.com/a.WebP?", "https://x.com/a.gif\nmore", "https://x.com/a.gif\r\n", "https://x.com/a.gifv",
        "https://x.com/a.gif#frag", "https://x.com/agif", "a b/c?d=e&f=g#h", "https://x.com/é.png", "ñ~-._!*'()",
        "https://x.com/a.ġif", "\u02FF", "https://images.example.com/cdn-cgi/image/width=1/https%3A%2F%2Fa.com%2Fb.png"
      ]
    end

    it "matches the legacy Ruby reference across edge cases" do
      [nil, "", "media2.dev.to", "a:b@c"].product([nil, 1000, -5, "880", ""], %w[cover scale-down]) do |dom, w, fit|
        edge_cases.each do |img_src|
          expected = legacy_cloudflare_image_url.call(dom, "cdn-cgi", w, 420, fit, img_src, img_src)
          actual = described_class.cloudflare_image_url(dom, "cdn-cgi", w, 420, fit, img_src, img_src)
          expect(actual).to eq(expected), [dom, w, fit, img_src].inspect
        end
      end
    end

    it "keeps Images::Optimizer.cloudflare output identical, including nested Cloudflare URLs" do
      kwarg_sets = [{ width: 821, height: 505, crop: "limit" }, { width: 821, crop: "crop" }, {}]
      edge_cases.product(kwarg_sets) do |img_src, kwargs|
        fit = kwargs[:crop] == "crop" ? "cover" : "scale-down"
        src = img_src&.start_with?("https://#{domain}/cdn-cgi/image") ? "https://a.com/b.png" : img_src
        expected = legacy_cloudflare_image_url.call(domain, "cdn-cgi", kwargs[:width], kwargs[:height], fit, img_src,
                                                    src)
        expect(optimizer_cloudflare.call(img_src, **kwargs)).to eq(expected), [img_src, kwargs].inspect
      end
    end

    it "declines values Addressable would convert or normalize so Images::Optimizer keeps Ruby semantics" do
      [
        [1000.0, "https://x.com/a.png"], [:wide, "https://x.com/a.png"], [2**64, "https://x.com/a.png"],
        [1, "https://x.com/e\u0301.png"], [1, "https://x.com/日本.png"], [1, "https://x.com/😀.gif"],
        [1, "https://x.com/a.png".b], [1, "https://x.com/\xFF.png"]
      ].each do |width, img_src|
        expect(described_class.cloudflare_image_url(domain, "cdn-cgi", width, 1, "cover", img_src, img_src)).to be_nil

        next unless img_src.valid_encoding?

        expected = legacy_cloudflare_image_url.call(domain, "cdn-cgi", width, nil, "scale-down", img_src, img_src)
        expect(optimizer_cloudflare.call(img_src, width: width)).to eq(expected), [width, img_src].inspect
      end
    end

    it "accepts ActiveSupport::SafeBuffer sources like Addressable" do
      img_src = ActiveSupport::SafeBuffer.new("https://x.com/a b.gif")
      expected = legacy_cloudflare_image_url.call(domain, "cdn-cgi", 1, 2, "cover", img_src, img_src)

      expect(described_class.cloudflare_image_url(domain, "cdn-cgi", 1, 2, "cover", img_src, img_src)).to eq(expected)
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["https://", "x.com", "/", ".", "gif", "GIF", "webp", "WeBp", ".gif", ".webp", ".GiF", ".WEBP", "png",
                "?", "#", "&", "=", " ", "%", "+", "\n", "\r", "~", "-", "_", "é", "ñ", "\u02FF", "\u0300", "日本",
                "🚀", "a", "Z", "9", ":", "@"]
      values = [nil, "", 0, 1000, -1, "880", "auto", "a b"]

      1_000.times do |iteration|
        img_src = Array.new(rng.rand(1..12)) { tokens.sample(random: rng) }.join
        src = rng.rand < 0.1 ? nil : img_src
        args = [[nil, "", "media2.dev.to", "a:b"].sample(random: rng), %w[cdn-cgi dynamic].sample(random: rng),
                values.sample(random: rng), values.sample(random: rng), %w[cover scale-down].sample(random: rng),
                img_src, src]

        expected = legacy_cloudflare_image_url.call(*args)
        actual = described_class.cloudflare_image_url(*args)
        message = "iteration #{iteration}: #{args.inspect}"
        if img_src.match?(/[\u0300-\u{10FFFF}]/)
          expect(actual).to be_nil, message
        else
          expect(actual).to eq(expected), message
        end

        kwargs = { width: args[2], height: args[3], crop: args[4] == "cover" ? "crop" : "limit" }
        expect(optimizer_cloudflare.call(img_src, **kwargs))
          .to eq(legacy_cloudflare_image_url.call(domain, "cdn-cgi", *args[2..4], img_src, img_src)), message
      end
    end
  end

  describe ".normalize_url" do
    let(:legacy_normalize_url) { ->(url) { Addressable::URI.parse(url).normalize.to_s } }

    let(:edge_cases) do
      [
        "https://media2.dev.to/dynamic/image/quality=100/https://dev-to-uploads.s3.amazonaws.com/uploads/logo.png",
        "https://media2.dev.to/image/width=190/https%3A%2F%2Fa.com%2Flogo.png", "/assets/12-abc123.png",
        "HTTPS://Example.COM", "http://a.com?x=1", "https://a.com./x", "https://a.com../x", "https://./x",
        "https://a.com:443/x", "http://a.com:080/x", "http://a.com:/x", "http://a.com:0/x", "http://a.com:08080/x",
        "http://a.com:443/x", "/a%41%2f%7e%25%zz%", "/a\"b<c>{d}|e^`\\", "/a[b]", "/a%3F%23", "/a?b;c&d=%3d&e+f%2bg%2B",
        "/a?%252b%25", "/a?", "/a?&", "/a?%26", "/a#", "/a#b#c?/%41", "/a?#b", "https://my_bucket.s3.amazonaws.com/a.png"
      ]
    end

    it "matches Addressable normalization across edge cases" do
      edge_cases.each do |url|
        actual = described_class.normalize_url(url)
        expect(actual).to eq(legacy_normalize_url.call(url)), url.inspect
        expect(actual.encoding).to eq(Encoding::UTF_8)
      end
    end

    it "declines URLs whose normalization needs Addressable" do
      [
        "", "relative.png", "//cdn.example.com/a.png", "ftp://a.com/x", "feed:http://a.com", "data:image/png;base64,A",
        "https://user@a.com/x", "https://[::1]/x", "https:///x", "https:/a.com/x", "https://a b.com/x",
        "https://a.com/ x", "https://a.com/x\n", "https://www.火.dev/IMAGE.png", "https://a.com/%C3%A9",
        "https://a.com/x?%80", "https://a.com:12a/x", "https://a.com/./x", "https://a.com/x/..", "/%2E%2E/x",
        "https://a%41.com/x", "https://a.com/x".encode("UTF-16LE"), "https://a.com/\xFF",
        ActiveSupport::SafeBuffer.new("https://a.com/x"), nil
      ].each do |url|
        expect(described_class.normalize_url(url)).to be_nil, url.inspect
      end
    end

    it "passes differential equivalence across 1,000 accepted generated inputs" do
      rng = Random.new(424_242)
      prefixes = ["https://a.com", "http://Ex.ample.com:8080", "/", "https://media2.dev.to", "HTTPS://Dev.TO.", ""]
      tokens = ["/", "//", "?", "#", "&", ";", "=", "+", "%", "%2b", "%2B", "%2F", "%41", "%7E", "%25", "%3A",
                "%20", "%3F", "%23", "%26", "%00", "%zz", "%4", ".", "..", ":", ":443", ":0", "@", "a", "B", "9", "-",
                "_", "~", "!", "$", "'", "(", ")", "*", ",", "[", "]", "\"", "<", ">", "{", "}", "|", "\\", "^", "`",
                ".com", "png"]
      accepted = 0

      10_000.times do |iteration|
        url = prefixes.sample(random: rng) + Array.new(rng.rand(1..12)) { tokens.sample(random: rng) }.join
        actual = described_class.normalize_url(url)
        next if actual.nil?

        accepted += 1
        expect(actual).to eq(legacy_normalize_url.call(url)), "iteration #{iteration}: #{url.inspect}"
        break if accepted == 1_000
      end
      expect(accepted).to eq(1_000)
    end
  end

  describe ".join_url" do
    let(:legacy_join_url) { ->(base, uri) { Addressable::URI.parse(base).join(uri).normalize.to_s } }

    let(:edge_cases) do
      [
        ["https://dev.to", ""], ["https://dev.to", "terms"], ["https://dev.to", "/terms"],
        ["https://dev.to", "?a=1"], ["https://dev.to", "#x"], ["https://dev.to", "x?y#z"], ["https://dev.to", "/x?"],
        ["https://dev.to", "/x#"], ["https://dev.to", "/a:b"], ["https://dev.to", "/a//b"],
        ["https://dev.to", "/t/c%2B%2B/page/2"], ["https://dev.to", "ben/comment/1abc"],
        ["https://dev.to", "/ben/my-post-1abc#comment-2xyz"], ["https://dev.to", "/enter?state=new-user"],
        ["http://localhost:3000", "/a?b"], ["https://Dev.To.", "terms"], ["HTTPS://dev.to:443", "x"],
        ["https://community.example.com", "/sitemap-index.xml"]
      ]
    end

    it "matches Addressable join + normalization across edge cases" do
      edge_cases.each do |base, uri|
        actual = described_class.join_url(base, uri)
        expect(actual).to eq(legacy_join_url.call(base, uri)), [base, uri].inspect
        expect(actual.encoding).to eq(Encoding::UTF_8)
      end
    end

    it "declines joins whose resolution or normalization needs Addressable" do
      [
        ["https://dev.to/base", "x"], ["https://dev.to?q", "x"], ["https://dev.to#f", "x"], ["https://", "x"],
        ["ftp://dev.to", "x"], ["dev.to", "x"], ["https://dev.to", "//x.com/a"], ["https://dev.to", "https://other.com/A"],
        ["https://dev.to", "a:b"], ["https://dev.to", "/a/../b"], ["https://dev.to", "a/./b"], ["https://dev.to", ".."],
        ["https://dev.to", "%2E%2E/x"], ["https://dev.to", "/a b"], ["https://dev.to", "/café"],
        ["https://user@dev.to", "x"], ["https://dev.to", "/x".encode("UTF-16LE")], ["https://dev.to", "/\xFF"],
        ["https://dev.to", ActiveSupport::SafeBuffer.new("/x")], ["https://dev.to", Addressable::URI.parse("/x")],
        ["https://dev.to", nil], [nil, "/x"]
      ].each do |base, uri|
        expect(described_class.join_url(base, uri)).to be_nil, [base, uri].inspect
      end
    end

    it "passes differential equivalence across 1,000 accepted generated inputs" do
      rng = Random.new(424_242)
      bases = ["https://dev.to", "http://localhost:3000", "HTTPS://Dev.TO.", "https://a.com:8080", "http://x.dev:80"]
      tokens = ["/", "//", "?", "#", "&", ";", "=", "+", "%", "%2b", "%2B", "%2F", "%41", "%7E", "%25", "%3A", "%20",
                "%3F", "%23", "%2E", "%zz", ".", "..", ":", "@", "a", "B", "9", "-", "_", "~", "!", "$", "'", "(", ")",
                "*", ",", "[", "]", "\"", "<", ">", "{", "}", "|", "\\", "^", "`", "comment", "t", "page"]
      accepted = 0

      10_000.times do |iteration|
        base = bases.sample(random: rng)
        uri = Array.new(rng.rand(1..12)) { tokens.sample(random: rng) }.join
        actual = described_class.join_url(base, uri)
        next if actual.nil?

        accepted += 1
        expect(actual).to eq(legacy_join_url.call(base, uri)), "iteration #{iteration}: #{[base, uri].inspect}"
        break if accepted == 1_000
      end
      expect(accepted).to eq(1_000)
    end
  end

  describe ".quickie_title_html" do
    let(:legacy_quickie_title_html) do
      lambda do |title, truncate_for_feed|
        processed_title = truncate_for_feed ? title.split("\n").first(6).join("\n") : title.dup
        processed_title.gsub!(/\n\s*\n/, "</p><p class=\"quickie-paragraph\">")
        processed_title.gsub!("\n", "<br>")
        if processed_title.include?("<br>") || processed_title.include?("</p><p")
          processed_title = "<p class=\"quickie-paragraph\">#{processed_title}</p>"
          processed_title.gsub!("<p class=\"quickie-paragraph\"></p>", "")
          processed_title.gsub!(%r{<p class="quickie-paragraph">\s*</p>}, "")
          processed_title.gsub!(/<p class="quickie-paragraph">\s+/, "<p class=\"quickie-paragraph\">")
          processed_title.gsub!(%r{\s+</p>}, "</p>")
        end
        processed_title += '<span class="quickie-read-more">...read more</span>' if truncate_for_feed
        processed_title.gsub(%r{https?://[^\s<>"{}|\\^`\[\]]+}) do |url|
          clean_url = url.gsub(%r{^https?://}, "").gsub(/^www\./, "").chomp("/")
          display_url = clean_url.length > 25 ? "#{clean_url[0..21]}..." : clean_url
          "<span style=\"text-decoration: underline;\">#{display_url}</span>"
        end
      end
    end

    let(:edge_cases) do
      [
        "", "Hello world", "a\nb", "a\n\nb", "a\n \t\n \n b", "a\r\nb", "a\r\n\r\nb", "\n\n", "\n\nhi\n\n", "  \n  ",
        "a\n \nb", "a\n \n\u0085b", "a\v\n\f\nb", "x<br>y", "x </p>", "x </p><p y",
        "<p class=\"quickie-paragraph\"></p>\nx", "<p class=\"quickie-paragraph\">  </p></p>\n",
        "see https://www.example.com/ now", "http://abcdefghijklmnopqrstuvwxyz.com", "http:// x", "httpx://y",
        "hhttps://a", "http:///", "https://www.", "https://a.dev\nnext", "https://a.dev/x?q=1&b=2#f\"quoted\"",
        "https://例え.テスト/日本語のパスはとても長いのでここで切り詰められます", "🎉 launch day!\n\nhttps://dev.to/🎉",
        "1\n2\n3\n4\n5\n6\n7\n8\n9", "a\n\n\n\n\n\n\n\n\n", "\n\n\n\n\n\n\n\n", "\n\na\n\nb\n\nc\n\nd\n\ne\n\nf\n\ng"
      ]
    end

    it "matches the legacy title_finalized and truncate_title_for_feed pipelines across edge cases" do
      edge_cases.product([false, true]) do |title, truncate_for_feed|
        actual = described_class.quickie_title_html(title, truncate_for_feed: truncate_for_feed)
        expect(actual).to eq(legacy_quickie_title_html.call(title, truncate_for_feed)),
                          [title, truncate_for_feed].inspect
        expect(actual.encoding).to eq(Encoding::UTF_8)
      end
    end

    it "declines titles that are not valid UTF-8 Strings" do
      ["x\n\xC3\xA9".b, "\xFF\nhttp://a", "a\nb".encode("UTF-16LE"), ActiveSupport::SafeBuffer.new("a\nb"), nil,
       :title].each do |title|
        expect(described_class.quickie_title_html(title)).to be_nil, title.inspect
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      pieces = ["\n", "\n", "\r\n", " ", "\t", "\v", "\f", "\r", " ", " ", "a", "word", "日本", "🎉", "é",
                "http", "https://", "http://", "www.", "/", "<br>", "</p>", "<p", "</p><p",
                "<p class=\"quickie-paragraph\">", "<p class=\"quickie-paragraph\"></p>", "example.com",
                "abcdefghijklmnopqrstuvwxyz", "\"", "<", ">", "[", "]", "{", "|", "\\", "^", "`", "?q=1&b=2", "#f",
                "s", ":", "hhttp"]

      truncate_modes = [false, true].freeze

      1_000.times do
        title = Array.new(rng.rand(1..30)) { pieces.sample(random: rng) }.join
        truncate_modes.each do |truncate_for_feed|
          expect(described_class.quickie_title_html(title, truncate_for_feed: truncate_for_feed))
            .to eq(legacy_quickie_title_html.call(title, truncate_for_feed)), [title, truncate_for_feed].inspect
        end
      end
    end
  end

  describe ".host_without_www" do
    let(:legacy_host_without_www) do
      lambda do |url|
        url = url.strip
        url = "http://#{url}" if Addressable::URI.parse(url).scheme.nil?
        Addressable::URI.parse(url).host.downcase.delete_prefix("www.")
      end
    end
    let(:helper_host) { Object.new.extend(ArticlesHelper) }

    it "matches the Addressable host extraction across edge cases" do
      [
        "https://www.example.com", "https://www.EXAMPLE.COM", "https://www.medium.com", "https://premedium.com",
        "www.example.com", " www.example.com ", "\0\t\vwww.a.com/x \r\n\0", "http://a.com:/x", "https://a.com#frag",
        "a.com?q=1:2", "a.com/b:c", "HTTPS://WwW.medium.com/@user/post", "https://a.com:080", "https://www.www.a.com",
        "git+ssh://Host.example.org/repo", "https://dev.to/ben/my-post-1abc?utm_source=x#comment"
      ].each do |url|
        actual = described_class.host_without_www(url)
        expect(actual).to eq(legacy_host_without_www.call(url)), url.inspect
        expect(actual.encoding).to eq(Encoding::UTF_8)
      end
    end

    it "declines URLs that need Addressable and keeps the helper's legacy result" do
      [
        "", "a.com:8080", "http:a.com", "1http://a.com", "http://", "/path", "::1", "//a.com:x", "https://user@a.com",
        "https://[::1]/x", "https://a.com:1a", "https://a.com:%31", "https://a<b.com", "https://exämple.com",
        "https://ÉXAMPLE.com", "https://a.com/\u{1f600}", " https://a.com/x".encode("UTF-16LE"),
        "https://a.com/\xFF", ActiveSupport::SafeBuffer.new("https://a.com"), nil
      ].each do |url|
        expect(described_class.host_without_www(url)).to be_nil, url.inspect
      end
      expect(helper_host.get_host_without_www("https://user@WWW.Medium.com")).to eq("Medium")
      expect(helper_host.get_host_without_www(" https://www.Éxample.com ")).to eq("éxample.com")
      expect { helper_host.get_host_without_www("a.com:8080") }.to raise_error(NoMethodError)
      expect { helper_host.get_host_without_www("1http://a.com") }.to raise_error(Addressable::URI::InvalidURIError)
    end

    it "passes differential equivalence across 1,000 accepted generated inputs" do
      rng = Random.new(424_242)
      tokens = ["http", "https", "HTTP", "git+ssh", "1x", "www.", "WWW.", "Example", "dev.to", "medium.com", "a", "b-c",
                "_", "%41", ":", "//", "/", "?", "#", "@", "[", "]", "::1", "80", "x", "<", ">", "{", "\"", "\\", "|",
                "`", " ", "\t", "\n", "\0", "é", "\u{1f600}", ".", "+", "-", "=", "&", ";", "~", "!", "(", ","]
      accepted = 0

      20_000.times do |iteration|
        url = Array.new(rng.rand(1..12)) { tokens.sample(random: rng) }.join
        actual = described_class.host_without_www(url)
        next if actual.nil?

        accepted += 1
        expected = legacy_host_without_www.call(url)
        expect(actual).to eq(expected), "iteration #{iteration}: #{url.inspect}"
        expect(helper_host.get_host_without_www(url)).to eq(expected == "medium.com" ? "Medium" : expected)
        break if accepted == 1_000
      end
      expect(accepted).to eq(1_000)
    end
  end

  describe ".content_includes_title" do
    let(:legacy_content_includes_title) do
      ->(content, title) { content.gsub(/[[:space:]]/, " ").include?(title.delete("…")) }
    end
    let(:feed_item_class) do
      Class.new do
        attr_reader :url, :title, :content

        def initialize(url:, title:, content:, categories: nil)
          @url = url
          @title = title
          @content = content
          @categories = categories
        end

        def [](field)
          instance_variable_get(:"@#{field}")
        end
      end
    end
    let(:medium_reply?) do
      lambda do |content, title, categories: nil|
        item = feed_item_class.new(url: " https://Medium.com/@user/reply-1 ", title: title, content: content,
                                   categories: categories)
        Feeds::CheckItemMediumReply.call(item)
      end
    end

    it "matches the whitespace-normalized include? check across edge cases" do
      [
        ["", ""], ["anything", ""], ["", "a"], ["anything", "……"], ["<p>Hello world</p>", "Hello world"],
        ["<p>Hello world</p>", "Goodbye"], ["I think this is right", "I think…"], ["abc", "a…b…c"],
        ["I think…", "I think… really"], ["I think…", "I think"], ["Hello\nworld", "Hello world"],
        ["Hello\r\nworld", "Hello world"], ["Hello\r\nworld", "Hello  world"], ["Hello\u00A0world", "Hello world"],
        ["a\u2028b\u0085c\u3000d\u1680e\u202Ff\u205Fg", "a b c d e f g"], ["Hello\nworld", "Hello\nworld"],
        ["Hello\u00A0world", "Hello\u00A0world"], ["tab\there", "\t"], ["a\u200Bb", "a b"], ["a\u200Bb", "a\u200Bb"],
        ["a\u180Eb", "a b"], ["日本語\nのタイトル 🎉", "日本語 のタイトル 🎉"], ["日本語のタイトル", "タイトル🎉"]
      ].each do |content, title|
        expected = legacy_content_includes_title.call(content, title)
        expect(described_class.content_includes_title(content, title)).to be(expected), [content, title].inspect
        expect(medium_reply?.call(content, title)).to be(expected)
      end
      expect(medium_reply?.call("Hello world", "Hello world", categories: ["dev"])).to be(false)
    end

    it "declines non-UTF-8 and invalid strings and keeps the service's legacy result" do
      [
        [nil, "a"], ["a", nil], ["a\xFFb", "a"], ["a", "\xFF"], ["ab".encode("UTF-16LE"), "a"], ["ab".b, "a"],
        ["ab", "a".encode("US-ASCII")], [ActiveSupport::SafeBuffer.new("ab"), "a"], [:ab, "a"]
      ].each do |content, title|
        expect(described_class.content_includes_title(content, title)).to be_nil, [content, title].inspect
      end
      expect(medium_reply?.call("Hello\nworld", "Hello world".encode("US-ASCII"))).to be(true)
      expect(medium_reply?.call("ab".b, "a".b)).to be(true)
      expect { medium_reply?.call(nil, "a") }.to raise_error(NoMethodError)
      expect { medium_reply?.call("a\xFFb", "a") }.to raise_error(ArgumentError)
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["a", "b", "Hello", "world", " ", "  ", "\n", "\r\n", "\t", "\v", "\f", "\u0085", "\u00A0", "\u1680",
                "\u2000", "\u200A", "\u200B", "\u2028", "\u202F", "\u205F", "\u3000", "…", "...", "<p>", "</p>",
                "é", "日本", "\u{1F600}", "-", "."]
      positives = 0

      1_000.times do |iteration|
        content = Array.new(rng.rand(1..16)) { tokens.sample(random: rng) }.join
        title = if rng.rand < 0.5
                  start = rng.rand(content.length)
                  content[start, rng.rand(1..8)].gsub(/[[:space:]]/) { rng.rand < 0.8 ? " " : _1 }
                else
                  Array.new(rng.rand(1..4)) { tokens.sample(random: rng) }.join
                end
        title = title.chars.flat_map { |char| rng.rand < 0.1 ? [char, "…"] : [char] }.join

        expected = legacy_content_includes_title.call(content, title)
        positives += 1 if expected
        message = "iteration #{iteration}: #{[content, title].inspect}"
        expect(described_class.content_includes_title(content, title)).to be(expected), message
        expect(medium_reply?.call(content, title)).to be(expected)
      end
      expect(positives).to be_between(200, 800)
    end
  end

  describe ".subforem_request_domain" do
    let(:legacy_subforem_request_domain) do
      lambda do |raw_domain|
        parsed_host = begin
          URI.parse(raw_domain).host
        rescue StandardError
          nil
        end
        parsed_host.presence ||
          raw_domain.gsub(%r{\Ahttps?://}, "").split("/").first&.split(":")&.first.presence || raw_domain
      end
    end
    let(:middleware) { Middlewares::SetSubforem.new(->(_env) { [200, {}, []] }) }

    it "matches the URI.parse domain extraction across edge cases" do
      [
        "dev.to", "DEV.to", "community.example.com", "localhost", "localhost:3000", "dev.to:443", "dev.to:",
        "127.0.0.1:3000", "1a:2", "a-b.c-d:0", ".:1", "...", "-", "dev.to".b, "dev.to:3000".b,
        "dev.to".encode("US-ASCII")
      ].each do |raw|
        actual = described_class.subforem_request_domain(raw)
        expect(actual).to eq(legacy_subforem_request_domain.call(raw)), raw.inspect
        expect(actual.encoding).to eq(raw.encoding)
      end
      host = +"dev.to"
      expect(described_class.subforem_request_domain(host)).to equal(host)
    end

    it "declines domains that need URI.parse and keeps the middleware's legacy result" do
      [
        "", " ", ":3000", "https://dev.to", "http://dev.to:3000/x", "dev.to/path", "dev.to:443:1", "dev.to:x",
        " dev.to", "dev_to", "user@example.com", "[::1]:3000", "dév.to", "dev.to\n", "dev.to".encode("UTF-16LE"),
        ActiveSupport::SafeBuffer.new("dev.to"), nil, ["dev.to"]
      ].each do |raw|
        expect(described_class.subforem_request_domain(raw)).to be_nil, raw.inspect
      end
      expect(middleware.__send__(:legacy_request_domain, "https://Override.example.com/x"))
        .to eq("Override.example.com")
      expect(middleware.__send__(:legacy_request_domain, ":3000")).to eq(":3000")
      expect(middleware.__send__(:legacy_request_domain, "http:/a.com")).to eq("http")
    end

    it "passes differential equivalence across 1,000 accepted generated inputs" do
      rng = Random.new(424_242)
      tokens = ["dev", "to", "DEV", "example", "com", "localhost", "a", "b-c", "1", "443", "3000", ".", ".", "-", ":",
                ":", "//", "/", "http", "https", "@", "_", "[", "]", " ", "\n", "é", "%41", "?", "#", "+"]
      accepted = 0

      20_000.times do |iteration|
        raw = Array.new(rng.rand(1..6)) { tokens.sample(random: rng) }.join
        actual = described_class.subforem_request_domain(raw)
        next if actual.nil?

        accepted += 1
        expected = legacy_subforem_request_domain.call(raw)
        expect(actual).to eq(expected), "iteration #{iteration}: #{raw.inspect}"
        expect(middleware.__send__(:legacy_request_domain, raw)).to eq(expected)
        break if accepted == 1_000
      end
      expect(accepted).to eq(1_000)
    end
  end

  describe ".subforem_subdomain_host" do
    let(:legacy_subforem_subdomain_host) do
      ->(host, sld, tld) { !(host =~ /^([^.]+)\.#{sld}\.#{tld}$/).nil? }
    end

    it "matches the interpolated Regexp across edge cases" do
      [
        ["dev.to", "dev", "to"], ["www.dev.to", "dev", "to"], ["a.b.dev.to", "dev", "to"], ["xdev.to", "dev", "to"],
        ["a.dev.to", "dev", "to"], ["a.DEV.to", "dev", "to"], ["a.bbc.co.uk", "bbc", "co.uk"],
        ["a.bbc.coxuk", "bbc", "co.uk"], ["a.bbc.co-uk", "bbc", "co.uk"], [".dev.to", "dev", "to"],
        ["a.dev.to.", "dev", "to"], ["a.devxto", "dev", "to"], ["a-b.my-site.io", "my-site", "io"],
        ["", "dev", "to"], ["community.example.com".b, "example", "com"]
      ].each do |host, sld, tld|
        expect(described_class.subforem_subdomain_host(host, sld, tld))
          .to eq(legacy_subforem_subdomain_host.call(host, sld, tld)), [host, sld, tld].inspect
      end
    end

    it "declines hosts and labels that need the Regexp" do
      [
        ["a.dev.to", "", "to"], ["a.dev.to", "dev", ""], ["a.dev.to", "d.v", "to"], ["a.dev.to", "de*", "to"],
        ["a.dev.to", "dev", "t+"], ["a.dev.to\n", "dev", "to"], ["a b.dev.to", "dev", "to"],
        ["a_b.dev.to", "dev", "to"], ["ä.dev.to", "dev", "to"], ["a.dev.to".encode("UTF-16LE"), "dev", "to"],
        [nil, "dev", "to"], ["a.dev.to", nil, "to"], ["a.dev.to", "dev", :to]
      ].each do |host, sld, tld|
        expect(described_class.subforem_subdomain_host(host, sld, tld)).to be_nil, [host, sld, tld].inspect
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      labels = %w[dev to co uk bbc example com a b x my-site io DEV 1 -]
      positives = 0

      1_000.times do |iteration|
        sld = labels.sample(random: rng)
        tld = Array.new(rng.rand(1..2)) { labels.sample(random: rng) }.join(".")
        host = Array.new(rng.rand(1..5)) { (labels + [sld, tld, "", "x"]).sample(random: rng) }.join(".")
        host = [host, "#{labels.sample(random: rng)}.#{sld}.#{tld}"].sample(random: rng)
        actual = described_class.subforem_subdomain_host(host, sld, tld)
        expect(actual).to eq(legacy_subforem_subdomain_host.call(host, sld, tld)),
                          "iteration #{iteration}: #{[host, sld, tld].inspect}"
        positives += 1 if actual
      end
      expect(positives).to be_between(200, 800)
    end
  end

  describe ".original_host_valid" do
    let(:legacy_original_host_valid) do
      lambda do |host|
        host_without_port = host.split(":").first
        host_without_port.match?(Middlewares::RestoreOriginalHost::VALID_HOST_REGEXP) ||
          host_without_port == "localhost"
      end
    end
    let(:middleware) { Middlewares::RestoreOriginalHost.new(->(env) { [200, env, []] }) }

    it "matches the host Regexp across edge cases" do
      [
        "mlh.forem.wtf", "sub-domain.example.com", "localhost", "localhost:3000", "DEV.TO", "dev.to:443", "a.bc",
        "1.2.3.ab", "a.cd:x:y", "a.cd:", "a.b", "a.b2", "a.b-cd", "a..cd", "-a.cd", "a-.cd", "a.cd.", ".a.cd",
        "a.c1d", "1.2.3.4", "xn--d1a.com", "LOCALHOST", "localhost.:", "a--b.cd", "ab", "invalid host",
        "host\nname", "host;name", "http://host.com", "dev.to".b, "dev.to".encode("US-ASCII")
      ].each do |host|
        expect(described_class.original_host_valid(host)).to eq(legacy_original_host_valid.call(host)), host.inspect
      end
    end

    it "declines hosts that need the legacy check and keeps the middleware's legacy result" do
      ["", ":", ":::", ":3000", "\u212Aa.com", "a.co\u017F", "dév.to", "a.com:\xFF", "\xFF.com".b,
       "dev.to".encode("UTF-16LE"), nil, :host].each do |host|
        expect(described_class.original_host_valid(host)).to be_nil, host.inspect
      end
      expect(middleware.__send__(:valid_host?, "\u212Aa.com")).to be(true)
      expect(middleware.__send__(:valid_host?, "dév.to")).to be(false)
      expect(middleware.__send__(:valid_host?, ":3000")).to be(false)
      expect { middleware.__send__(:valid_host?, ":::") }.to raise_error(NoMethodError)
      expect { middleware.__send__(:valid_host?, "a.com:\xFF") }.to raise_error(ArgumentError)
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = ["dev", "to", "DEV", "forem", "com", "a", "b2", "1", "localhost", "xn", "wtf", ".", ".", ".", "-", "-",
                ":", "443", " ", "_", "/", ";", "\n", "é"]
      positives = 0

      1_000.times do |iteration|
        host = if rng.rand < 0.3
                 Array.new(rng.rand(1..3)) { %w[dev forem mlh sub-domain a1 DEV].sample(random: rng) }.join(".")
               else
                 Array.new(rng.rand(1..7)) { tokens.sample(random: rng) }.join
               end
        host = "#{host}.#{%w[to com wtf].sample(random: rng)}" if rng.rand < 0.4
        host = "#{host}:#{rng.rand(1..65_535)}" if rng.rand < 0.2
        actual = described_class.original_host_valid(host)
        expected = begin
          legacy_original_host_valid.call(host)
        rescue NoMethodError, ArgumentError
          nil
        end
        message = "iteration #{iteration}: #{host.inspect}"
        if actual.nil?
          expect(host.ascii_only? && !host.start_with?(":")).to be(false), message
        else
          expect(actual).to eq(expected), message
          positives += 1 if actual
        end
        env = { "HTTP_HOST" => "practicaldev.herokuapp.com", "HTTP_FASTLY_ORIG_HOST" => host }
        if expected.nil?
          expect { middleware.call(env) }.to raise_error(NoMethodError), message
        else
          expect(middleware.call(env)[1]["HTTP_HOST"]).to eq(expected ? host : "practicaldev.herokuapp.com"), message
        end
      end
      expect(positives).to be_between(200, 800)
    end
  end

  describe ".inline_svg_icon (CrayonsHelper#crayons_icon_tag)" do
    let(:view) do
      Class.new do
        include InlineSvg::ActionView::Helpers
        include CrayonsHelper
      end.new
    end
    let(:icon_names) do
      root = Rails.root.join("app/assets/images")
      Dir.glob(root.join("**/*.svg")).map { |path| path.delete_prefix("#{root}/").delete_suffix(".svg") }.sort
    end
    # The pre-ForemNative body of CrayonsHelper#crayons_icon_tag.
    let(:legacy_crayons_icon_tag) do
      lambda do |name, native: false, **opts|
        name = name.to_s
        icon_name = name.ends_with?(".svg") ? name : "#{name}.svg"
        icon_class = ["crayons-icon", ("crayons-icon--default" if native), opts.delete(:class)].compact.join(" ")
        opts[:width] ||= 24
        opts[:height] ||= 24
        view.inline_svg_tag(icon_name, aria: true, class: icon_class, **opts)
      end
    end

    # Title ids are random; make both renderers draw the same ids.
    def with_fixed_title_ids
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("fixed")
      yield
    end

    it "matches inline_svg_tag for common icon options" do
      with_fixed_title_ids do
        [
          ["small-medal", {}], ["x", { class: "pointer-events-none" }], ["twemoji/flag", { native: true }],
          ["small-overflow-horizontal", { class: "pointer-events-none", title: "Menu" }],
          [:search, { aria_hidden: true }], ["chevron-down", { width: 16, height: "16" }],
          ["checkmark", { title: "Tom & \"Jerry\" <3 😀", class: "a & b" }], ["lock", { title: "" }],
          ["external-link", { aria_hidden: false, title: nil }], ["copy", { aria_hidden: "false" }]
        ].each do |name, opts|
          expected = legacy_crayons_icon_tag.call(name, **opts.dup)
          actual = view.crayons_icon_tag(name, **opts.dup)
          expect(actual).to eq(expected), [name, opts].inspect
          expect(actual).to be_html_safe
        end
      end
    end

    it "declines what needs Nokogiri and keeps the helper's legacy result" do
      svg = "<svg viewBox=\"0 0 1 1\"></svg>\n"
      expect(described_class.inline_svg_icon(svg, "c", "24", "24")).to eq(
        "<svg viewBox=\"0 0 1 1\" role=\"img\" class=\"c\" width=\"24\" height=\"24\"></svg>\n",
      )
      expect(described_class.inline_svg_icon("<svg><title>t</title></svg>\n", "c", "24", "24")).to be_nil
      [["c\"", "24", "24"], ["c\n", "24", "24"], ["c", 24, "24"], [nil, "24", "24"], ["c", "24", "\xFF"],
       ["c", "24", "\xFF".b], ["c", "24", "24".encode("UTF-16LE")]].each do |args|
        expect(described_class.inline_svg_icon(svg, *args)).to be_nil, args.inspect
      end
      expect(described_class.inline_svg_icon(svg, "c", "24", "24", title: "t")).to be_nil
      expect(described_class.inline_svg_icon(svg, "c", "24", "24", aria_hidden: true)).to be_nil
      with_fixed_title_ids do
        [
          ["x", { title: "a\rb" }], ["x", { style: "color: red" }], ["x", { width: 1.5 }], ["x", { aria_hidden: :yes }],
          ["x", { data: { a: 1 } }], ["no-such-icon", {}], ["x", { class: "a\"b" }]
        ].each do |name, opts|
          expect(view.crayons_icon_tag(name, **opts.dup)).to eq(legacy_crayons_icon_tag.call(name, **opts.dup))
        end
      end
      allow(InlineSvg.configuration).to receive(:custom_transformations).and_return(no_attribute: {})
      expect(view.__send__(:native_crayons_icon_tag, "x.svg", "c", { width: 24, height: 24 })).to be_nil
    end

    it "passes differential equivalence across every icon and 1,000 generated option sets" do
      rng = Random.new(424_242)
      pieces = ["crayons-icon", "pointer-events-none", " ", "  ", "a", "Zz", "&", "&amp;", "<", ">", "\"", "'", "é",
                "中", "😀", "\u00A0", "\u2028", "\t", "\n", "\r", "\u0001", "\u007F", "\u0085", "\uFFFE", "16", "24"]
      word = -> { Array.new(rng.rand(1..4)) { pieces.sample(random: rng) }.join }
      native_hits = 0

      with_fixed_title_ids do
        icon_names.each do |name|
          expect(view.crayons_icon_tag(name)).to eq(legacy_crayons_icon_tag.call(name)), name
          expect(view.crayons_icon_tag(name, title: name)).to eq(legacy_crayons_icon_tag.call(name, title: name)), name
        end

        1_000.times do |iteration|
          name = icon_names.sample(random: rng)
          opts = {}
          opts[:native] = true if rng.rand < 0.2
          opts[:class] = word.call if rng.rand < 0.6
          opts[:title] = word.call if rng.rand < 0.5
          opts[:aria_hidden] = [true, false, "true", word.call].sample(random: rng) if rng.rand < 0.3
          opts[:width] = [16, 24, "16", word.call].sample(random: rng) if rng.rand < 0.3
          opts[:height] = [16, 24, "16", word.call].sample(random: rng) if rng.rand < 0.3
          native_opts = { width: 24, height: 24 }.merge(opts.except(:native, :class).compact_blank)
          native_hits += 1 if view.__send__(:native_crayons_icon_tag, "#{name}.svg", "c", native_opts)
          expect(view.crayons_icon_tag(name, **opts.dup)).to eq(legacy_crayons_icon_tag.call(name, **opts.dup)),
                                                             "iteration #{iteration}: #{[name, opts].inspect}"
        end
      end
      expect(native_hits).to be > 400
    end
  end

  describe ".public_suffix_domain" do
    let(:legacy_public_suffix_domain) do
      lambda do |host|
        PublicSuffix.parse(host, default_rule: nil).domain
      rescue PublicSuffix::DomainInvalid
        false
      end
    end
    let(:cookie_middleware) { Middlewares::SetCookieDomain.new(->(env) { [200, env, []] }) }

    it "matches PublicSuffix.parse(host, default_rule: nil).domain across normal, wildcard, and exception rules" do
      [
        "dev.to", "DEV.TO", "community.example.com", "a.b.example.co.uk", "  EXAMPLE.COM. \t\r\n",
        "bar.foo.ck", "www.ck", "sub.www.ck", "city.kawasaki.jp", "www.city.kawasaki.jp",
        "bar.foo.kawasaki.jp", "my-app.s3.amazonaws.com", "foo_bar.example.com", "example.com".b,
        "sub.example.com".b, "example.com".encode("US-ASCII"), nil, "", "   ", ".", ".example.com",
        "example.com..", "..com", "com", "co.uk", "ck", "foo.ck", "kawasaki.jp", "foo.kawasaki.jp",
        "localhost", "127.0.0.1", "example.invalidtld", "example.com:3000", "http://example.com"
      ].each do |host|
        expected = legacy_public_suffix_domain.call(host)
        actual = described_class.public_suffix_domain(host)
        expect(actual).to eq(expected), host.inspect
        expect(actual.encoding).to eq(host.encoding) if actual.is_a?(String)
        expect(cookie_middleware.root_domain(host)).to eq(expected || host), host.inspect
      end

      host = +"dev.to"
      expect(described_class.public_suffix_domain(host)).to equal(host)
    end

    it "declines non-ASCII, NUL, embedded newlines, and consecutive dots so callers fall back to PublicSuffix" do
      [
        "dév.to", "example.公司.cn", "example..com", "foo\nbar.com", "example.com\0",
        "dev.to".encode("UTF-16LE"), ActiveSupport::SafeBuffer.new("dev.to"), :dev_to
      ].each do |host|
        expect(described_class.public_suffix_domain(host)).to be_nil, host.inspect
      end
      expect(cookie_middleware.root_domain("sub.example.公司.cn")).to eq("example.公司.cn")
      expect(cookie_middleware.root_domain("example..com")).to eq("example.com")
    end

    it "passes differential equivalence across 1,000 accepted generated inputs" do
      rng = Random.new(424_242)
      labels = %w[dev to DEV example com co uk ck www city kawasaki jp amazonaws s3 sub my-site io localhost 127 0 1
                  invalidtld]
      tlds = %w[to com io dev co.uk ck www.ck kawasaki.jp city.kawasaki.jp s3.amazonaws.com invalidtld]
      tokens = labels + [".", ".", "-", "_", ":", "3000", "://", "http", " ", "\t", "\r", "\v", "\f"]
      accepted = 0
      valid_count = 0

      20_000.times do |iteration|
        sample = if rng.rand < 0.5
                   "#{Array.new(rng.rand(1..3)) { labels.sample(random: rng) }.join('.')}.#{tlds.sample(random: rng)}"
                 else
                   Array.new(rng.rand(1..6)) { tokens.sample(random: rng) }.join
                 end
        actual = described_class.public_suffix_domain(sample)
        next if actual.nil?

        accepted += 1
        expected = legacy_public_suffix_domain.call(sample)
        valid_count += 1 if expected
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(actual).to eq(expected), message
        expect(cookie_middleware.root_domain(sample)).to eq(expected || sample), message
        break if accepted == 1_000
      end
      expect(accepted).to eq(1_000)
      expect(valid_count).to be_between(200, 800)
    end
  end

  describe ".public_suffix_subdomain_host" do
    let(:legacy_public_suffix_subdomain_host) do
      lambda do |host|
        parsed = PublicSuffix.parse(host, default_rule: nil)
        !(host =~ /^([^.]+)\.#{parsed.sld}\.#{parsed.tld}$/).nil?
      rescue PublicSuffix::DomainInvalid
        :invalid
      end
    end

    it "matches the PublicSuffix.parse + subdomain Regexp pipeline in Middlewares::SetSubforem" do
      [
        "community.example.com", "example.com", "a.b.example.com", "SUB.example.com",
        "sub.EXAMPLE.com", "COMMUNITY.EXAMPLE.COM", "sub.example.com.", "sub.bbc.co.uk",
        "bbc.co.uk", "a.b.bbc.co.uk", "sub.www.ck", "www.ck", "sub.foo.ck", "bar.sub.foo.ck",
        "foo.ck", "ck", "com", "localhost", "127.0.0.1", "example.invalidtld", "example.com:3000",
        "http://example.com", "", ".", ".example.com", nil, "community.example.com".b,
        "community.example.com".encode("US-ASCII")
      ].each do |host|
        expect(described_class.public_suffix_subdomain_host(host))
          .to eq(legacy_public_suffix_subdomain_host.call(host)), host.inspect
      end
    end

    it "declines hosts outside [A-Za-z0-9.-] or non-ASCII so SetSubforem can fall back" do
      [
        "foo_bar.example.com", "  sub.example.com  ", "dév.to", "sub.example.公司.cn",
        "sub..example.com", "sub.example.com\n", "sub.example.com".encode("UTF-16LE"),
        ActiveSupport::SafeBuffer.new("sub.example.com"), :host
      ].each do |host|
        expect(described_class.public_suffix_subdomain_host(host)).to be_nil, host.inspect
      end
    end

    it "passes differential equivalence across 1,000 accepted generated inputs" do
      rng = Random.new(424_242)
      labels = %w[dev to bbc example com a b sub my-site io DEV 1 - localhost invalid]
      tlds = %w[to com io co.uk ck www.ck kawasaki.jp city.kawasaki.jp invalid]
      accepted = 0
      subdomains = 0

      20_000.times do |iteration|
        host = if rng.rand < 0.5
                 "#{labels.sample(random: rng)}.#{labels.sample(random: rng)}.#{tlds.sample(random: rng)}"
               else
                 Array.new(rng.rand(1..5)) { labels.sample(random: rng) }.join(".")
               end
        actual = described_class.public_suffix_subdomain_host(host)
        next if actual.nil?

        accepted += 1
        expected = legacy_public_suffix_subdomain_host.call(host)
        subdomains += 1 if expected == true
        expect(actual).to eq(expected), "iteration #{iteration}: #{host.inspect}"
        break if accepted == 1_000
      end
      expect(accepted).to eq(1_000)
      expect(subdomains).to be_between(200, 800)
    end
  end

  describe ".full_sanitize (ActionView::Base.full_sanitizer.sanitize)" do
    let(:legacy_sanitize) { ->(html) { ActionView::Base.full_sanitizer.sanitize(html) } }

    let(:edge_cases) do
      [
        "",
        "plain text without markup",
        "日本語 🎉 café naïve 👨‍👩‍👧‍👦 e\u0301",
        "<p>Hello <b>world</b>!</p>",
        "<div class=\"a\" data-x=\"1 > 2\" data-y='3 < 4' disabled>text</div>",
        "<a href=https://dev.to/ben/post?a=1&amp;b=2 target=_blank rel=noopener>link</a>",
        "<!DOCTYPE html><!-- comment --><!----><p>doc</p>",
        "Tom & Jerry &amp; &lt; &gt; &quot; &#39; &#x27; &apos; &nbsp; &#160; &#xA0;",
        "&#x25B8; &middot; &copy; &reg; &trade; &mdash; &ndash; &hellip; &lsquo; &rsquo; &ldquo; &rdquo; &rarr;",
        "&euro; &bull; &larr; &uarr; &darr; &harr; &minus; &lowast; &le; &ge; &ne; &equiv; &asymp; &infin;",
        "&ensp; &emsp; &thinsp; &zwnj; &zwj; &lrm; &rlm; &fnof; &dagger; &Dagger; &permil; &prime; &Prime; &radic;",
        "&#0; &#128; &#130; &#145; &#146; &#147; &#148; &#150; &#151; &#153; &#159;",
        "&#xD800; &#xDFFF; &#x110000; &#999999999999999; &#00038; &#128512; &#x1F600; &#X1f680; &#; &#x;",
        "a < b && c > d\u00A0e\r\nf\rg",
        "https://dev.to/search?q=rust&sort=latest&page=2",
        "<pre>\nline 1\nline 2</pre>",
        "<pre>\r\nline 1\r\nline 2</pre>",
        "<pre>\rline 1\rline 2</pre>",
        "<pre>\n\ndouble newline keeps one</pre>",
        "<pre><code>\nline 1</code></pre>",
        "<svg viewBox=\"0 0 24 24\"><title>Enter &amp; exit</title><g><path d=\"M0 0\"/></g></svg>",
        "<svg><defs><linearGradient id=\"g\"><stop offset=\"0%\"/></linearGradient></defs><circle r=\"5\"/></svg>",
        "<svg><svg viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\"/></svg></svg>",
        "<svg/>after",
        "<table>\n<thead>\n<tr><th>H1</th><th>H2</th></tr>\n</thead>\n" \
        "<tbody>\n<tr><td>C1</td><td><b>C2</b></td></tr>\n</tbody>\n" \
        "<tfoot>\n<tr><td>F1</td><td>F2</td></tr>\n</tfoot>\n</table>",
        "<table><caption>Table <b>Caption</b></caption><colgroup><col span=\"2\"/></colgroup>" \
        "<tr><th>H</th><td><svg><path d=\"M0 0\"/></svg>Data</td></tr></table>",
        "<style>.a > .b { content: \"<x>\"; }</style>",
        "<script>const a = 1 < 2 && 3 > 1;</script>",
        "<iframe src=\"https://youtube.com/embed/1\">fallback <b>text</b></iframe>",
        "<textarea>\n<b>raw</b> &amp; text</textarea>",
        "<textarea>\r\n<b>raw</b> &lt;text&gt;</textarea>",
        "<title>Title &amp; Text</title>",
      ]
    end

    it "matches ActionView::Base.full_sanitizer.sanitize across edge cases and editor guide HTML" do
      edge_cases.each do |html|
        expected = legacy_sanitize.call(html)
        expect(described_class.full_sanitize(html)).to eq(expected), html.inspect
      end

      raw_guide = Rails.root.join("app/views/pages/_editor_guide_text.en.html.erb").read
      guide_without_erb = raw_guide.gsub(/<%=.*?%>/, "").gsub(/<%.*?%>/, "")
      expect(described_class.full_sanitize(guide_without_erb)).to eq(legacy_sanitize.call(guide_without_erb))
    end

    it "declines malformed table markup, implicit cell closures, scoping elements, and SVG breakouts" do
      malformed_and_quirky_cases = [
        # P2 regression: implicit cell closure on </tr> followed by foster-parented stray text
        "<table><tr><td>A</tr> stray</td></table>",
        "<table><tr><th>A</tr> stray</th></table>",
        # Other end tags that implicitly close an open <td> or <th> in HTML5 "in cell" mode
        "<table><tr><td>A</tbody> stray</td></table>",
        "<table><thead><tr><td>A</thead> stray</td></tr></table>",
        "<table><tfoot><tr><td>A</tfoot> stray</td></tr></table>",
        "<table><tr><td>A</table> stray</td>",
        "<table><tr><td>A</th> stray</td></tr></table>",
        "<table><tr><th>A</td> stray</th></tr></table>",
        # Start tags inside <td>/<th> that implicitly close the cell in HTML5 "in cell" mode
        "<table><tr><td>A<tr> stray</td></tr></table>",
        "<table><tr><td>A<td>B</td> stray</tr></table>",
        "<table><tr><td>A<th>B</th> stray</tr></table>",
        "<table><tr><td>A<tbody><tr><td>B</td></tr></tbody> stray</tr></table>",
        "<table><tr><td>A<thead><tr><td>B</td></tr></thead> stray</tr></table>",
        "<table><tr><td>A<tfoot><tr><td>B</td></tr></tfoot> stray</tr></table>",
        "<table><tr><td>A<caption>B</caption> stray</tr></table>",
        "<table><tr><td>A<colgroup><col></colgroup> stray</tr></table>",
        "<table><tr><td>A<col> stray</td></tr></table>",
        "<table><tr><td><table><tr><td>nested</td></tr></table></td></tr></table>",
        # Mismatched section/caption/colgroup/row transitions and foster-parented text/elements
        "<table><thead><tr><td>A</tr></tbody> stray</thead></table>",
        "<table><tbody><tr><td>A</td></tr></thead>stray</table>",
        "<table><caption>A<tr><td>B</td></tr>stray</caption></table>",
        "<table><caption>A</table>stray",
        "<table><colgroup>stray</colgroup><tr><td>A</td></tr></table>",
        "<table><colgroup><span>A</span></colgroup><tr><td>B</td></tr></table>",
        "<table><col><tr><td>A</td></tr></table>",
        "<table><tr><td>1</td></tr>stray<td>2</td></table>",
        "<table><b>stray</b><tr><td>1</td></tr></table>",
        "<table><tr><span>stray</span><td>1</td></tr></table>",
        "<table><tr>stray<td>1</td></tr></table>",
        # Unclosed, orphan, or self-closing table elements
        "<table><tr><td>unclosed",
        "<table><tr><td>A</td>",
        "<table><tr><td>A</td></tr>",
        "</td><td>orphan</td>",
        "</tr><tr><td>orphan</td></tr>",
        "</table>",
        "<table/><tr><td>A</td></tr>",
        "<table><tr/><td>A</td></table>",
        "<table><tr><td/>A</tr></table>",
        "<table><tr><th/>A</tr></table>",
        # HTML5 scoping elements inside <td> that prevent </td> from closing the cell
        "<table><tr><td><object>A</td></tr>stray</table>",
        "<table><tr><td><marquee>A</td></tr>stray</table>",
        "<table><tr><td><applet>A</td></tr>stray</table>",
        "<table><tr><td><template>A</td></tr>stray</table>",
        # SVG foreign-content breakout tags and ancestor HTML end tags inside <svg>
        "<table><tr><td><svg>A</td></tr>stray</svg></table>",
        "<div><svg></div><p>after</p></svg>",
        "<svg><p>breakout</p></svg>",
        "<svg><div>breakout</div></svg>",
        "<svg><b>breakout</b></svg>",
        "<svg><table><tr><td>breakout</td></tr></table></svg>",
        "<svg><foreignObject><p>html</p></foreignObject></svg>",
        "<svg><desc>description</desc></svg>",
        "<svg><title><b>tag in svg title</b></title></svg>",
        "<svg/></svg>",
        "</svg>",
        "<svg><path d=\"M0 0\">",
        # Other HTML5 tokenizer / tree-builder edge cases
        "null\x00byte",
        "\uFEFFbom",
        "<!-- unclosed",
        "<!-->abrupt",
        "<!--->",
        "<?xml version=\"1.0\"?><span>pi</span>",
        "<div attr=\"unclosed>",
        "<div attr=unclosed\"quote>text</div>",
        "&CounterClockwiseContourIntegral;",
        "&copy=1",
        "&notanentity;",
        "&#123",
        "&#x1F600",
        "<pre>&#10;newline entity</pre>",
        "<textarea>&#10;newline entity</textarea>",
        "<title><b>tag in title</b></title>",
        "<script><!--</script><p>visible</p><script>--></script>",
        "<script><script></script><p>after</p>",
        "<style/>body { color: red; }",
        "<script/>alert(1)",
        "<iframe/>fallback",
        "<xmp><b>raw</b></xmp>",
        "<plaintext><b>raw</b>",
        "<noembed><b>raw</b></noembed>",
        "<noframes><b>raw</b></noframes>",
        "<noscript><b>raw</b></noscript>",
        "<select><option>opt</option><input></select>",
      ]

      # Specifically verify the P2 reviewer reproduction case foster-parents " stray" before "A"
      p2_repro = "<table><tr><td>A</tr> stray</td></table>"
      expect(described_class.full_sanitize(p2_repro)).to be_nil
      expect(legacy_sanitize.call(p2_repro)).to eq(" strayA")

      malformed_and_quirky_cases.each do |quirky|
        expect(described_class.full_sanitize(quirky)).to be_nil, quirky.inspect
        expected = legacy_sanitize.call(quirky)
        article = build(:article, processed_html: quirky)
        expect(article.body_text).to eq(expected[0..7000]), quirky.inspect
      end
    end

    it "declines non-Strings and non-UTF-8 encodings" do
      [nil, false, 123, :sym, ActiveSupport::SafeBuffer.new("<p>x</p>"), "<p>x</p>".b,
       "<p>x</p>".encode("UTF-16LE"), "<p>\xFF</p>"].each do |input|
        expect(described_class.full_sanitize(input)).to be_nil, input.inspect
      end
    end

    it "passes differential equivalence across 1,000 generated HTML fragments" do
      rng = Random.new(424_242)
      pieces = [
        "", "hello", "world", " ", "\n", "\r\n", "\r", "\t", "\u00A0", "é", "日本", "🚀",
        "&", "&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&nbsp;", "&middot;", "&copy;", "&mdash;", "&ndash;",
        "&#39;", "&#x25B8;", "&#160;", "&#0;", "&#128;", "&#146;", "&#128512;", "&#xD800;", "&#;",
        "&unknown;", "&copy=1", "&#123", "?a=1&b=2&utm_source=dev",
        "<", ">", "a < b", "x > y", "<p>", "</p>", "<br>", "<br/>", "<div class=\"a > b\" data-x='c < d'>", "</div>",
        "<a href=\"https://dev.to?a=1&amp;b=2\" target=_blank>", "</a>",
        "<a href=https://dev.to/ben/post>",
        "<!-- comment -->", "<!DOCTYPE html>",
        "<pre>\ncode</pre>", "<pre>\r\ncode</pre>", "<pre><code>\ncode</code></pre>",
        "<svg viewBox=\"0 0 24 24\"><title>Icon</title><path d=\"M0 0\"/></svg>",
        "<table>\n<thead>\n<tr><th>H</th></tr>\n</thead>\n<tbody>\n<tr><td>D</td></tr>\n</tbody>\n</table>",
        "<table><tr><td>1</td></tr>stray<td>2</td></table>",
        "<table><tr><td>A</tr> stray</td></table>",
        "<style>.a > .b { color: red; }</style>",
        "<script>const x = 1 < 2 && 3 > 1;</script>",
        "<iframe src=\"https://youtube.com/embed/1\">fallback</iframe>",
        "<textarea>\nraw <b>html</b> &amp;</textarea>",
        "<title>Title &amp; Text</title>",
        "<xmp><b>x</b></xmp>", "null\x00byte", "\uFEFFbom", "<div unclosed"
      ]
      native_hits = 0

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..10)) { pieces.sample(random: rng) }.join
        expected = legacy_sanitize.call(sample)
        native = described_class.full_sanitize(sample)
        native_hits += 1 unless native.nil?
        expect(native || expected).to eq(expected), "iteration #{iteration}: #{sample.inspect}"
      end

      expect(native_hits).to be > 400
    end

    it "passes adversarial differential equivalence across 1,000 generated table, SVG, and scoping fragments" do
      rng = Random.new(987_654)
      table_svg_tokens = [
        "<table>", "</table>", "<table/>",
        "<thead>", "</thead>", "<tbody>", "</tbody>", "<tfoot>", "</tfoot>",
        "<caption>", "</caption>", "<colgroup>", "</colgroup>", "<col>", "<col/>",
        "<tr>", "</tr>", "<tr/>", "<td>", "</td>", "<td/>", "<th>", "</th>", "<th/>",
        "<svg>", "</svg>", "<svg/>", "<path d=\"M0 0\"/>", "<g>", "</g>", "<title>", "</title>",
        "<object>", "</object>", "<marquee>", "</marquee>", "<applet>", "</applet>", "<template>", "</template>",
        "<p>", "</p>", "<div>", "</div>", "<b>", "</b>", "<br>",
        "A", "B", "stray", " ", "\n", "&amp;", "&lt;"
      ]

      1_000.times do |iteration|
        sample = if rng.rand < 0.25
                   # Mix valid table structures with random perturbations
                   "<table><thead><tr><th>#{table_svg_tokens.sample(random: rng)}</th></tr></thead>" \
                     "<tbody><tr><td>A#{table_svg_tokens.sample(random: rng)}</td>" \
                     "<td>#{table_svg_tokens.sample(random: rng)}B</td></tr></tbody></table>"
                 else
                   "<table>#{Array.new(rng.rand(2..10)) { table_svg_tokens.sample(random: rng) }.join}</table>"
                 end
        expected = legacy_sanitize.call(sample)
        native = described_class.full_sanitize(sample)
        expect(native || expected).to eq(expected), "iteration #{iteration}: #{sample.inspect}"
      end
    end
  end

  describe ".sanitize_strip_all_tags and .sanitized_text_preview (truncate(sanitize(html, tags: [])))" do
    # Mirrors `ActionView::Helpers::SanitizeHelper#sanitize(html, tags: [])` with the app's HTML5
    # sanitizer vendor (`config.load_defaults 8.0`) and `TextHelper#truncate(text, length:)`.
    let(:safe_list_sanitizer) { Rails::HTML5::SafeListSanitizer.new }
    let(:legacy_strip_all_tags) do
      ->(html) { html && ActiveSupport::SafeBuffer.new(safe_list_sanitizer.sanitize(html, tags: [])) }
    end
    let(:legacy_preview) do
      lambda do |html, length|
        text = legacy_strip_all_tags.call(html)
        ERB::Util.html_escape(text.truncate(length)) if text
      end
    end
    let(:article_html) do
      code_panel = <<~HTML
        <div class="highlight js-code-highlight">
        <pre class="highlight ruby"><code><span class="k">def</span> <span class="nf">x</span>
          <span class="mi">1</span> <span class="o">&lt;</span> 2 &amp;&amp; "ok"
        <span class="k">end</span>
        </code></pre>
        <div class="highlight__panel js-actions-panel">
        <div class="highlight__panel-action js-fullscreen-code-action">
            <svg xmlns="http://www.w3.org/2000/svg" width="20px" height="20px" viewbox="0 0 24 24" class="highlight-action crayons-icon highlight-action--fullscreen-on"><title>Enter fullscreen mode</title>
            <path d="M16 3h6v6h-2V5h-4V3zM2 3h6v2H4v4H2V3z"></path>
        </svg>
        </div>
        </div>
        </div>
      HTML
      link = %(<a href="https://dev.to/a?b=1&amp;c=2">link</a>)
      paragraph = %(<p>Rust &amp; Ruby #{link} &mdash; caf&eacute; "quoted" it's 😀 東京.</p>\n)
      %(<h2>\n  <a name="intro" href="#intro">\n  </a>\n  Intro\n</h2>\n#{paragraph * 3}#{code_panel}) * 8
    end

    it "matches sanitize(html, tags: []) and its truncated preview on rendered article HTML" do
      expect(described_class.sanitize_strip_all_tags(article_html)).to eq(legacy_strip_all_tags.call(article_html))

      [3, 4, 10, 150, 200, 5_000, 100_000].each do |length|
        expect(described_class.sanitized_text_preview(article_html, length))
          .to eq(legacy_preview.call(article_html, length)), "length #{length}"
      end
      # ActionView escapes a truncated preview a second time; the fast path keeps that exact output.
      expect(described_class.sanitized_text_preview(article_html, 150)).to include("Rust &amp;amp; Ruby")
    end

    it "matches edge cases, including SVG pruning that differs from full_sanitize" do
      svg = %(a<svg viewBox="0 0 1 1"><title>Copy &amp; paste</title>\n<path d="M0"></path>x</svg>b)
      expect(described_class.full_sanitize(svg)).to eq("aCopy &amp; paste\nxb")
      expect(described_class.sanitize_strip_all_tags(svg)).to eq("ab")
      preview_lengths = [3, 8, 20, 150]

      [
        "", "plain", "a < b > c", "\r\nline\rbreak\n", "&amp;&lt;&gt;&quot;&#39;&apos;&nbsp;\u00A0",
        "<p>\"Hi\" it's <b>long</b> enough to truncate here</p>", "😀😀😀😀😀😀", "東京東京東京東京",
        "<pre>\nkept</pre><textarea>\n&lt;b&gt;</textarea><iframe>i&lt;</iframe>",
        "<script>if (a < b && c) {}</script><style>p > a {}</style><!-- gone -->",
        "<table>\n<thead>\n<tr><th>H &amp; I</th></tr>\n</thead>\n<tbody>\n<tr><td>D</td></tr>\n</tbody>\n</table>",
        "<p>#{'x' * 400}</p>", svg * 30, "a<svg><svg/>hidden</svg>b"
      ].each do |html|
        expect(described_class.sanitize_strip_all_tags(html)).to eq(legacy_strip_all_tags.call(html)), html.inspect
        preview_lengths.each do |length|
          expect(described_class.sanitized_text_preview(html, length))
            .to eq(legacy_preview.call(html, length)), "#{html.inspect} length #{length}"
        end
      end
    end

    it "returns nil for HTML outside the fast path so callers fall back to ActionView" do
      long = "<p>#{'a' * 400}</p>"
      ["<math><mi>x</mi></math>#{long}", "#{long}<table>stray</table>", "<p>x &notanentity; y</p>#{long}",
       "<svg><p>breakout</p></svg>", "<svg><g><svg></g></svg>visible</svg>",
       "<g><svg></g>visible</svg>", "<text><svg></text>visible</svg>",
       "null\x00byte#{long}", "\uFEFF#{long}"].each do |html|
        expect(described_class.sanitize_strip_all_tags(html)).to be_nil, html.inspect
        expect(described_class.sanitized_text_preview(html, 150)).to be_nil, html.inspect
      end
    end

    it "returns nil for non-String, non-UTF-8, or invalid inputs and out-of-range lengths" do
      expect(described_class.sanitized_text_preview(nil, 150)).to be_nil
      expect(described_class.sanitized_text_preview(ActiveSupport::SafeBuffer.new("abc"), 150)).to be_nil
      expect(described_class.sanitized_text_preview("abc".b, 150)).to be_nil
      expect(described_class.sanitized_text_preview("bad \xFF utf8", 150)).to be_nil
      expect(described_class.sanitized_text_preview("abc", 2)).to be_nil
      expect(described_class.sanitized_text_preview("abc", 100_001)).to be_nil
      expect(described_class.sanitized_text_preview("abc", 150.0)).to be_nil
      expect(described_class.sanitize_strip_all_tags(nil)).to be_nil
    end

    it "passes differential equivalence across 1,000 seeded HTML documents and preview lengths" do
      rng = Random.new(424_242)
      pieces = [
        "", "hello", "world", " ", "\n", "\r\n", "\t", "\u00A0", "é", "日本", "🚀", "\"q\"", "it's",
        "&", "&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&nbsp;", "&copy;", "&mdash;", "&eacute;",
        "&#39;", "&#x25B8;", "&#160;", "&#128;", "&#128512;", "&#xD800;",
        "< ", ">", "a < b", "<p>", "</p>", "<br>", "<h2>", "</h2>", "<em>", "</em>", "<code>", "</code>",
        "<a href=\"https://dev.to?a=1&amp;b=2\" title='x > y'>", "</a>", "<img src=\"x.png\" alt=\"a & b\">",
        "<!-- comment -->", "<pre>\ncode</pre>", "<pre><code>\ncode &lt;T&gt;</code></pre>",
        "<svg viewBox=\"0 0 24 24\"><title>Icon &amp; label</title><path d=\"M0 0\"/></svg>",
        "<svg><g><text>svg text</text></g></svg>", "<svg/>",
        "<table>\n<thead>\n<tr><th>H</th></tr>\n</thead>\n<tbody>\n<tr><td>D</td></tr>\n</tbody>\n</table>",
        "<style>.a > .b {}</style>", "<script>1 < 2 && 3 > 1</script>", "<iframe src=\"x\">fallback</iframe>",
        "<textarea>\nraw <b>html</b></textarea>", "Lorem ipsum dolor sit amet, consectetur adipiscing elit. " * 3
      ]
      # Constructs the fast path declines (MathML, foster-parented table text, unknown or
      # semicolon-less references, lone surrogates); mixed into every other document.
      declined_pieces = ["<math><mi>x</mi></math>", "<table>stray</table>", "&unknown;", "&copy=1", "&#123"]
      lengths = [3, 4, 5, 10, 30, 150, 200, 1_000]
      native_hits = 0

      1_000.times do |iteration|
        in_domain = iteration.even?
        pool = in_domain ? pieces : pieces + declined_pieces
        html = Array.new(rng.rand(1..24)) { pool.sample(random: rng) }.join
        length = rng.rand < 0.5 ? lengths.sample(random: rng) : rng.rand(3..400)

        expected_text = legacy_strip_all_tags.call(html)
        native_text = described_class.sanitize_strip_all_tags(html)
        expect(native_text || expected_text).to eq(expected_text), "iteration #{iteration}: #{html.inspect}"

        expected = legacy_preview.call(html, length)
        native = described_class.sanitized_text_preview(html, length)
        native_hits += 1 unless native.nil?
        expect(native).not_to be_nil, "iteration #{iteration}: #{html.inspect}" if in_domain
        expect(native || expected).to eq(expected), "iteration #{iteration} (length #{length}): #{html.inspect}"
      end

      expect(native_hits).to be > 500
    end
  end

  describe ".comment_title (Comment#title)" do
    # Mirrors the visible-text pipeline of `Comment#title` (`legacy_title`) with the app's HTML5
    # sanitizer vendor; `nil` marks the image-only label, which stays in Ruby.
    let(:view_helpers) do
      Class.new do
        include ActionView::Helpers::SanitizeHelper
        include ActionView::Helpers::TextHelper
      end.new
    end
    let(:legacy_comment_title) do
      lambda do |html, length|
        text = view_helpers.strip_tags(html).strip
        next nil if text.blank? && html.include?("<img")

        truncated = view_helpers.truncate(text, length: length).gsub("&#39;", "'").gsub("&amp;", "&")
        Nokogiri::HTML.fragment(truncated).text
      end
    end

    it "matches Comment#title on rendered comment HTML" do
      html = <<~HTML
        <p>Thanks <a class="mentioned-user" href="https://dev.to/ben">@ben</a>! Rust &amp; Ruby &lt;3 &mdash;
        "quoted" it's caf&eacute; 😀 東京&nbsp;tower.</p>
        <div class="highlight js-code-highlight"><pre class="highlight ruby"><code>a &lt; b &amp;&amp; c</code></pre></div>
      HTML
      [3, 5, 10, 30, 80, 150, 500].each do |length|
        expected = legacy_comment_title.call(html, length)
        actual = described_class.comment_title(html, length)
        expect(actual || expected).to eq(expected), "length #{length}"
      end
      expect(described_class.comment_title(html, 500)).to eq(legacy_comment_title.call(html, 500))
      expect(described_class.comment_title(html, 500)).to include("Rust & Ruby <3 —", "café", "東京 tower")
    end

    it "matches edge cases" do
      title_lengths = [5, 80, 150]
      [
        "plain", "  padded \n", "<p>a &amp; b &lt; c &gt; d</p>", "<p>\"Hi\" it's <b>bold</b></p>",
        "&amp;&lt;&gt;&quot;&#39;&apos;", "😀" * 200, "東京" * 100, "<p>#{'x' * 80}</p>", "<p>#{'x' * 81}</p>",
        "<p>#{'x' * 72}&amp;yyyyyyyy</p>", "<p>a\u0085b</p>", "<p>tab\there</p>", "<pre>\n  code\n</pre>",
        "<p>&amp;lt;script&amp;gt; &amp;amp; &amp;#39;</p>", "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>",
        "<p>&nbsp;</p>"
      ].each do |html|
        title_lengths.each do |length|
          expected = legacy_comment_title.call(html, length)
          actual = described_class.comment_title(html, length)
          expect(actual || expected).to eq(expected), "#{html.inspect} length #{length}"
        end
        # Only a truncation cutting through a character reference may defer to Ruby here.
        expect(described_class.comment_title(html, 1_000)).to eq(legacy_comment_title.call(html, 1_000)), html.inspect
      end
    end

    it "returns nil outside the fast path so Comment#title falls back to legacy_title" do
      [
        "<p>#{'x' * 76}&amp;yy</p>", "<p>#{'x' * 75}&lt;yy</p>", "<p>#{'x' * 74}&nbsp;yyy</p>", # cut references
        "", "   ", "<img src=\"x.png\">", "<p> </p>", "<p><img src=\"x\">   </p>", # blank text
        "<p>a\fb</p>", "<p>a\vb</p>", "<p>a&#13;b</p>", "﻿abc", "a￿b", # libxml2-mangled characters
        "<math><mi>x</mi></math>", "<p>x &notanentity; y</p>" # full_sanitize edge cases
      ].each do |html|
        expect(described_class.comment_title(html, 80)).to be_nil, html.inspect
      end
    end

    it "returns nil for non-String, non-UTF-8, or invalid inputs and out-of-range lengths" do
      expect(described_class.comment_title(nil, 80)).to be_nil
      expect(described_class.comment_title(ActiveSupport::SafeBuffer.new("abc"), 80)).to be_nil
      expect(described_class.comment_title("abc".b, 80)).to be_nil
      expect(described_class.comment_title("bad \xFF utf8", 80)).to be_nil
      expect(described_class.comment_title("abc", 2)).to be_nil
      expect(described_class.comment_title("abc", 100_001)).to be_nil
      expect(described_class.comment_title("abc", 80.0)).to be_nil
    end

    it "passes differential equivalence across 1,000 seeded comment documents and lengths" do
      rng = Random.new(424_242)
      pieces = [
        "", "hello", "world", " ", "\n", "\t", " ", "é", "日本", "🚀", "\"q\"", "it's", "'", "\"",
        "&", "&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&nbsp;", "&copy;", "&mdash;", "&eacute;",
        "&#39;", "&#x25B8;", "&#160;", "&#128;", "&#128512;", "a < b", "x > y", "<p>", "</p>", "<br>",
        "<em>", "</em>", "<code>", "</code>", "<blockquote>", "</blockquote>",
        "<a class=\"mentioned-user\" href=\"https://dev.to/ben\">@ben</a>",
        "<a href=\"https://dev.to?a=1&amp;b=2\" rel=\"nofollow\">", "</a>", "<img src=\"x.png\" alt=\"a & b\">",
        "<!-- comment -->", "<pre><code>\ncode &lt;T&gt;</code></pre>", "Lorem ipsum dolor sit amet. " * 3
      ]
      # Constructs the fast path declines; mixed into every other document.
      declined_pieces = ["\f", "\v", "&#13;", "﻿", " ", "<math><mi>x</mi></math>", "&unknown;"]
      lengths = [3, 4, 5, 10, 30, 80, 150, 200]
      native_hits = 0

      1_000.times do |iteration|
        in_domain = iteration.even?
        pool = in_domain ? pieces : pieces + declined_pieces
        html = Array.new(rng.rand(1..24)) { pool.sample(random: rng) }.join
        length = rng.rand < 0.5 ? lengths.sample(random: rng) : rng.rand(3..300)

        expected = legacy_comment_title.call(html, length)
        native = described_class.comment_title(html, length)
        native_hits += 1 unless native.nil?
        expect(native || expected).to eq(expected), "iteration #{iteration} (length #{length}): #{html.inspect}"
      end

      expect(native_hits).to be > 500
    end
  end

  describe ".slugify_heading_anchor (AgentSessionRenderers::HeadingAnchors.slugify)" do
    let(:legacy_slugify_heading_anchor) do
      lambda do |heading_html|
        text = CGI.unescapeHTML(heading_html.to_s.gsub(/<[^>]*>/, ""))
        text.strip.downcase.gsub(AgentSessionRenderers::HeadingAnchors::SLUG_DISALLOWED, "").tr(" ", "-")
      end
    end

    it "matches HeadingAnchors.slugify across edge cases" do
      [
        "",
        "   \t\n\r\0  ",
        "!!! ???",
        "Getting Started",
        "FAQ &amp; Troubleshooting",
        "What&#39;s New in v2.0?",
        "Astro vs WordPress: the practical comparison",
        "Work through a small-business example_now",
        "Call <code>run()</code> <em>now</em>",
        "Überblick über Café",
        "İstanbul ОΣ 日本語 カタカナ 한글 🎉",
        "&<i></i>amp; &apos; &quot; &lt;b&gt; &gt; &#x41; &#X42; &#0067; &#1114111;",
        "unclosed <tag and <a\nb>kept",
        ". leading-and-trailing ! ",
      ].each do |heading_html|
        expected = legacy_slugify_heading_anchor.call(heading_html)
        expect(described_class.slugify_heading_anchor(heading_html)).to eq(expected), heading_html.inspect
        expect(AgentSessionRenderers::HeadingAnchors.slugify(heading_html)).to eq(expected), heading_html.inspect
      end
    end

    it "declines non-UTF-8 strings, non-Strings, surrogate entities, and out-of-domain code points" do
      [
        nil,
        :heading,
        ActiveSupport::SafeBuffer.new("Getting Started"),
        "Getting Started".b,
        "Getting Started".encode("US-ASCII"),
        "Getting Started".encode("UTF-16LE"),
        "invalid \xFF byte",
        "&#xD800;",
        "&#55296;",
        "circled Ⓐ",
      ].each do |input|
        expect(described_class.slugify_heading_anchor(input)).to be_nil, input.inspect
      end

      [nil, :heading, ActiveSupport::SafeBuffer.new("Getting <b>Started</b>"), "circled Ⓐ"].each do |input|
        expect(AgentSessionRenderers::HeadingAnchors.slugify(input))
          .to eq(legacy_slugify_heading_anchor.call(input)), input.inspect
      end
      expect { AgentSessionRenderers::HeadingAnchors.slugify("&#xD800;") }.to raise_error(ArgumentError)
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = [
        "", "Getting", "Started", "v2.0?", "example_now", "small-business", " ", "  ", "\t", "\n", "\r", "\0",
        "<code>", "</code>", "<em>", "</em>", "<a href=\"#x\">", "<span\nclass='y'>", "<unclosed", ">",
        "&amp;", "&apos;", "&quot;", "&lt;", "&gt;", "&nbsp;", "&#39;", "&#x27;", "&#X1F680;", "&#0065;", "&#1114111;",
        "Überblick", "Café", "İstanbul", "e\u0301", "ОΣ", "日本語", "カタカナ", "한글", "🎉", "—", "…", ":", "!", "?"
      ]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..8)) { tokens.sample(random: rng) }.join
        expected = legacy_slugify_heading_anchor.call(sample)
        actual = described_class.slugify_heading_anchor(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(actual).to eq(expected), message
        expect(AgentSessionRenderers::HeadingAnchors.slugify(sample)).to eq(expected), message
      end
    end
  end

  describe ".beautified_url (ApplicationHelper#beautified_url)" do
    let(:legacy_beautified_url) do
      lambda do |url|
        url.sub(%r{\A((https?|ftp):/)?/}, "").sub(/\?.*/, "").chomp("/")
      rescue StandardError
        url
      end
    end
    let(:helper_host) { Object.new.extend(ApplicationHelper) }

    it "matches ApplicationHelper#beautified_url across edge cases" do
      [
        "",
        "/",
        "//",
        "//github.com/",
        "/github.com//",
        "https://github.com",
        "http://github.com/",
        "ftp://files.example.com/pub/",
        "https://github.com?a=3",
        "https://github.com/?a=3&b=4",
        "https://github.com/rails",
        "https://github.com/rails/rails/?tab=readme",
        "https:/github.com/",
        "ftp:/files.example.com/",
        "HTTPS://github.com/",
        "https://github.com?a=1\nb=2/",
        "https://github.com/?a=1\n",
        "https://github.com?a=1\r\nb=2/",
        "https://github.com?a=1?b=2\n?c=3/",
        "https://例え.テスト/パス/?q=🎉/",
      ].each do |url|
        expected = legacy_beautified_url.call(url)
        expect(described_class.beautified_url(url)).to eq(expected), url.inspect
        expect(helper_host.beautified_url(url)).to eq(expected), url.inspect
      end
    end

    it "declines non-UTF-8 strings and non-Strings and preserves the helper's legacy result" do
      [
        nil,
        false,
        123,
        :url,
        ActiveSupport::SafeBuffer.new("https://github.com/"),
        "https://github.com/".b,
        "https://github.com/".encode("US-ASCII"),
        "https://github.com/".encode("UTF-16LE"),
        "https://github.com/\xFF",
      ].each do |input|
        expect(described_class.beautified_url(input)).to be_nil, input.inspect
        expect(helper_host.beautified_url(input)).to eq(legacy_beautified_url.call(input)), input.inspect
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = [
        "", "https://", "http://", "ftp://", "HTTPS://", "https:/", "ftp:/", "/", "//",
        "github.com", "dev.to", "example.com/path", "/rails", "/pub/", "?", "?a=1", "&b=2",
        "?q=rust&page=2", "\n", "\r\n", "\r", "#frag", "例え.テスト", "🎉", ":"
      ]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..8)) { tokens.sample(random: rng) }.join
        expected = legacy_beautified_url.call(sample)
        actual = described_class.beautified_url(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(actual).to eq(expected), message
        expect(helper_host.beautified_url(sample)).to eq(expected), message
      end
    end
  end

  describe ".parse_emojis (Html::Parser#parse_emojis)" do
    let(:legacy_parse_emojis) do
      lambda do |html|
        out = html.dup
        out.gsub!(/:([\w+-]+):/) do |match|
          described_class.emoji_by_alias(Regexp.last_match(1)) || match
        end
        out
      end
    end

    it "resolves standard, disability, skin-tone, and punctuation gemoji aliases" do
      expected_aliases = {
        "joy" => "😂",
        "+1" => "👍",
        "-1" => "👎",
        "100" => "💯",
        "1234" => "🔢",
        "1st_place_medal" => "🥇",
        "8ball" => "🎱",
        "e-mail" => "📧",
        "non-potable_water" => "🚱",
        "guide_dog" => "🦮",
        "service_dog" => "🐕‍🦺",
        "person_with_probing_cane" => "🧑‍🦯",
        "man_with_probing_cane" => "👨‍🦯",
        "woman_with_probing_cane" => "👩‍🦯",
        "person_in_motorized_wheelchair" => "🧑‍🦼",
        "person_in_manual_wheelchair" => "🧑‍🦽",
        "wheelchair" => "♿",
        "rocket" => "🚀",
        "heart" => "❤️",
        "tada" => "🎉",
        "zzz" => "💤"
      }

      expected_aliases.each do |alias_name, raw|
        expect(described_class.emoji_by_alias(alias_name)).to eq(raw), alias_name
        token = ":#{alias_name}:"
        expect(described_class.parse_emojis(token)).to eq(raw), token
        wrapped = "prefix #{token} suffix"
        expect(described_class.parse_emojis(wrapped)).to eq("prefix #{raw} suffix"), wrapped
      end

      expect(described_class.emoji_by_alias("not_a_valid_emoji_alias")).to be_nil
      expect(described_class.emoji_by_alias("")).to be_nil
      expect(described_class.emoji_by_alias(nil)).to be_nil
    end

    it "matches legacy regexp behavior on adjacent, overlapping, and unknown colon patterns" do
      cases = [
        "",
        "plain text without colons",
        "single : colon and trailing:",
        ":leading_only",
        "::",
        ":::",
        ":joy:",
        ":+1: :-1: :100: :e-mail: :non-potable_water: :1st_place_medal:",
        ":not_an_emoji:",
        ":not_an_emoji:joy:",
        ":not_an_emoji::joy:",
        ":joy:not_an_emoji:",
        ":joy::not_an_emoji:",
        ":joy:joy:",
        ":joy::joy:",
        ":::joy:::",
        ":hello world:joy:",
        ":JOY: :Joy: :joy:",
        "日本語 :joy: café 👨‍👩‍👧‍👦",
        "<p>Hello :joy: and <a href=\"https://dev.to:3000/:joy:\">:rocket:</a></p>",
      ]

      cases.each do |input|
        expected = legacy_parse_emojis.call(input)
        actual = described_class.parse_emojis(input)
        expect(actual).to eq(expected), input.inspect
        expect(Html::Parser.new(input.dup).parse_emojis.html).to eq(expected), input.inspect
      end

      unchanged = +"no emojis :not_a_valid_alias: here"
      expect(described_class.parse_emojis(unchanged)).to equal(unchanged)
    end

    it "declines non-Strings, SafeBuffer, and non-UTF-8 encodings while Html::Parser falls back cleanly" do
      [nil, false, 123, :joy, ActiveSupport::SafeBuffer.new(":joy:"), ":joy:".b,
       ":joy:".encode("US-ASCII"), ":joy:".encode("UTF-16LE"), +":joy:\xFF"].each do |input|
        expect(described_class.parse_emojis(input)).to be_nil, input.inspect
      end

      safe_buf = ActiveSupport::SafeBuffer.new("Hello :joy:!")
      expect(Html::Parser.new(safe_buf).parse_emojis.html).to eq("Hello 😂!")
      safe_buf_no_emoji = ActiveSupport::SafeBuffer.new("Hello world!")
      expect(Html::Parser.new(safe_buf_no_emoji).parse_emojis.html).to eq("Hello world!")
    end

    it "passes differential equivalence across 1,000 generated strings" do
      rng = Random.new(424_242)
      known_aliases = %w[
        joy +1 -1 100 1234 1st_place_medal 8ball e-mail non-potable_water
        guide_dog service_dog wheelchair rocket heart fire tada star sparkles
        warning white_check_mark x wave eyes pray clap musclecomputerzzz
      ]
      tokens = [
        ":", "::", ":::", "joy", "+1", "-1", "100", "rocket", "heart", "not_an_emoji", "unknown_123",
        "JOY", "hello world", " ", "\n", "<p>", "</p>", "<code>", "</code>", "日本語", "🎉",
        "https://dev.to:3000/path", "a_b-c+d"
      ]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..12)) do
          if rng.rand < 0.35
            ":#{known_aliases.sample(random: rng)}:"
          else
            tokens.sample(random: rng)
          end
        end.join

        expected = legacy_parse_emojis.call(sample)
        actual = described_class.parse_emojis(sample)
        expect(actual).to eq(expected), "iteration #{iteration}: #{sample.inspect}"
      end
    end
  end

  describe ".escape_colon_emojis_in_codeblock (Html::Parser#escape_colon_emojis_in_codeblock)" do
    let(:legacy_escape) do
      escape_fn = nil
      escape_fn = lambda do |html|
        html_doc = Nokogiri::HTML.fragment(html)
        html_doc.children.each do |el|
          next if el.name == "code"

          if el.search("code").empty?
            next if el.parent.blank?

            parsed_html = el.to_html.dup
            if parsed_html.present?
              parsed_html.gsub!(/:([\w+-]+):/) do |match|
                described_class.emoji_by_alias(Regexp.last_match(1)) || match
              end
            end
            el.swap(parsed_html)
          else
            el.children = escape_fn.call(el.children.to_html)
          end
        end
        html_doc.to_html
      end
      escape_fn
    end

    it "matches legacy Nokogiri traversal across canonical HTML fragments with and without codeblocks" do
      canonical_cases = [
        "",
        "plain text :joy: and :+1:",
        "<code>:joy:</code>",
        "<code>:joy:</code><p>:joy:</p>",
        "<p>Hello :joy: and <code>:heart:</code> world :+1:!</p>",
        "<div class=\"highlight\"><pre class=\"highlight ruby\"><code>puts \":joy: :rocket:\"</code></pre></div>" \
        "<p>Outside :rocket: and <code>:fire:</code>!</p>",
        "<div><section><article><p>:joy: <code>:heart:</code> :+1:</p></article></section></div>",
        "<table>\n<thead><tr><th>:joy:</th></tr></thead>\n" \
        "<tbody><tr>\n<td><code>:joy:</code></td>\n<td>:+1:</td>\n</tr></tbody>\n</table>",
        "<ul>\n<li>:joy:</li>\n<li>\n<code>:joy:</code> and :+1:</li>\n</ul>",
        "<p>Line 1 :joy:<br>Line 2 <img src=\"https://dev.to/a.png\" alt=\"pic\"></p><hr>",
        "<p>:joy: <svg viewbox=\"0 0 24 24\"><path d=\"M0 0\"></path></svg></p>",
        "<p>Tom &amp; Jerry &lt;3 &gt; :joy: in <a href=\"https://dev.to/a?x=1&amp;y=2\">:rocket:</a></p>",
        "<p>:not_an_emoji:joy: vs :not_an_emoji::joy: and <code>:not_an_emoji::joy:</code></p>",
        "<pre><code>:joy:</code>\n</pre>",
      ]

      canonical_cases.each do |html|
        expected = legacy_escape.call(html)
        actual = described_class.escape_colon_emojis_in_codeblock(html)
        expect(actual).to eq(expected), html.inspect
        expect(Html::Parser.new(html.dup).escape_colon_emojis_in_codeblock.html).to eq(expected), html.inspect
      end
    end

    it "declines non-canonical HTML fragments and edge cases while Html::Parser preserves legacy output" do
      non_canonical_cases = [
        "<br/>",
        "<div/>",
        "<P>:joy:</P>",
        "<p CLASS=\"x\">:joy:</p>",
        "<p class='x'>:joy:</p>",
        "<p class=x>:joy:</p>",
        "<td nowrap>:joy:</td>",
        "<p class=\"a\" class=\"b\">:joy:</p>",
        "<ul><li></li><li>:joy:</li></ul>",
        "<div><p>:joy:</p><p>:+1:</p></div>",
        "<h2>hello<code>:heart:</code></h2>",
        "<p>&nbsp; &copy; &#39; &#128512; :joy:</p>",
        "<p>a & b :joy:</p>",
        "<p>a < b :joy:</p>",
        "<p>a\x01b :joy:</p>",
        "<p>a\fb :joy:</p>",
        "<p title=\"a\x07b\">:joy:</p>",
        "<p>a\uFFFEb :joy:</p>",
        "<p>a\uFFFFb :joy:</p>",
        "<p data-title=\":joy:\">Hello <code>:heart:</code> :+1:</p>",
        "<p data-title=\":joy:\">Hello :+1:</p>",
        "<code>outer <code>:joy:</code> inner</code>",
        "<!-- :joy: --><p>:joy:</p>",
        "<p>:joy:",
        "<p><b>:joy:</p></b>",
        "<custom-element>:joy:</custom-element>",
        "<a href=\"https://dev.to/hello world\">:joy:</a>",
      ]

      non_canonical_cases.each do |html|
        expect(described_class.escape_colon_emojis_in_codeblock(html)).to be_nil, html.inspect
        expected = legacy_escape.call(html)
        expect(Html::Parser.new(html.dup).escape_colon_emojis_in_codeblock.html).to eq(expected), html.inspect
      end

      [nil, false, 123, :sym, ActiveSupport::SafeBuffer.new("<p>:joy:</p>"), "<p>:joy:</p>".b,
       "<p>:joy:</p>".encode("UTF-16LE"), +"<p>:joy:\xFF</p>"].each do |input|
        expect(described_class.escape_colon_emojis_in_codeblock(input)).to be_nil, input.inspect
      end
    end

    it "passes differential equivalence across 1,000 generated canonical HTML fragments" do
      rng = Random.new(424_242)
      text_pieces = [
        "hello", " :joy: ", " :+1: ", " :not_an_emoji:joy: ", " :not_an_emoji::joy: ",
        " &amp; ", " &lt; ", " &gt; ", " 日本語 ", " 🚀 ", " plain text "
      ]
      inline_fragments = [
        -> { "<code>#{text_pieces.sample(random: rng)}</code>" },
        -> { "<strong>#{text_pieces.sample(random: rng)}</strong>" },
        -> { "<em>#{text_pieces.sample(random: rng)}<code>:joy:</code></em>" },
        -> { "<a href=\"https://dev.to/post?a=1&amp;b=2\">#{text_pieces.sample(random: rng)}</a>" },
        -> { "<span class=\"crayons\">#{text_pieces.sample(random: rng)}</span>" },
        -> { "<br>" },
        -> { "<img src=\"https://dev.to/img.png\" alt=\"alt\">" },
      ]
      block_fragments = [
        lambda do
          inner = Array.new(rng.rand(1..4)) do
            rng.rand < 0.5 ? text_pieces.sample(random: rng) : inline_fragments.sample(random: rng).call
          end.join
          "<p>#{inner}</p>"
        end,
        lambda do
          "<div class=\"highlight\"><pre class=\"highlight ruby\">" \
            "<code>#{text_pieces.sample(random: rng)}</code></pre></div>"
        end,
        -> { "<h2>#{text_pieces.sample(random: rng)}<code>:heart:</code> text</h2>" },
        -> { "<blockquote><p>#{text_pieces.sample(random: rng)}<code>:joy:</code></p></blockquote>" },
      ]

      native_hits = 0
      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..5)) { block_fragments.sample(random: rng).call }.join("\n")
        expected = legacy_escape.call(sample)
        actual = described_class.escape_colon_emojis_in_codeblock(sample)
        native_hits += 1 unless actual.nil?
        expect(actual).to eq(expected), "iteration #{iteration}: #{sample.inspect}"
      end

      expect(native_hits).to eq(1_000)
    end

    it "passes adversarial differential equivalence across 1,000 arbitrary HTML fragments" do
      rng = Random.new(987_654)
      tokens = [
        "<p>", "</p>", "<div>", "</div>", "<code>", "</code>", "<pre>", "</pre>",
        "<span>", "</span>", "<ul>", "</ul>", "<li>", "</li>", "<br>", "<br/>",
        "<a href=\"https://dev.to?a=1&amp;b=2\">", "<a href=':joy:'>", "</a>",
        ":joy:", ":+1:", ":not_an_emoji:joy:", ":not_an_emoji::joy:", "hello", " ", "\n",
        "&amp;", "&lt;", "&gt;", "&nbsp;", "&#39;", "&", "<", ">", "<!-- :joy: -->"
      ]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..10)) { tokens.sample(random: rng) }.join
        expected = legacy_escape.call(sample)
        native = described_class.escape_colon_emojis_in_codeblock(sample)
        expect(native || expected).to eq(expected), "iteration #{iteration}: #{sample.inspect}"
        expect(Html::Parser.new(sample.dup).escape_colon_emojis_in_codeblock.html)
          .to eq(expected), "iteration #{iteration}: #{sample.inspect}"
      end
    end
  end

  describe ".title_for_metadata (Article#title_for_metadata)" do
    let(:legacy_title_for_metadata) do
      lambda do |title|
        title.gsub(/\s*\n\s*/, " ").gsub(/\s+/, " ").strip
      end
    end

    it "matches Article#title_for_metadata across edge cases" do
      [
        "",
        "   ",
        "\t\n\r\v\f\0",
        "This is a regular title",
        "Line one\nLine two",
        "First paragraph\n\nSecond paragraph",
        "Line one\n\n\nLine two",
        "  \nLine one\nLine two\n  ",
        "Line one  \n  Line two  \n  \n  Paragraph two",
        "Check this out\nhttps://example.com\n\nMore text",
        "These are the best ways to write a quickie:\n\n- Make it short\n- Make it great\n- Make it magoo\n\n" \
        "This is how you do it.\n\nOr is it how you do it?\n\nI don't know, is it really?\n\n" \
        "Really?\nReally?\nI dunno.",
        "\0\t\n\r\v\f  hello\t\r\nworld  \0\n",
        "a\0 \0b",
        "a\u00A0\u3000b\nc",
        "日本語\n\n🎉\tタイトル",
      ].each do |title|
        expected = legacy_title_for_metadata.call(title)
        expect(described_class.title_for_metadata(title)).to eq(expected), title.inspect
        if defined?(Article) && Article.method_defined?(:title_for_metadata) && title.present?
          article = Article.new(type_of: "status", title: title)
          expect(article.title_for_metadata).to eq(expected), title.inspect
        end
      end
    end

    it "declines non-UTF-8 strings and non-Strings and preserves Article#title_for_metadata fallback" do
      [
        nil,
        false,
        123,
        :title,
        ActiveSupport::SafeBuffer.new("Line one\nLine two"),
        "Line one\nLine two".b,
        "Line one\nLine two".encode("US-ASCII"),
        "Line one\nLine two".encode("UTF-16LE"),
        +"Line one\nLine two\xFF",
      ].each do |input|
        expect(described_class.title_for_metadata(input)).to be_nil, input.inspect
      end

      if defined?(Article) && Article.method_defined?(:title_for_metadata)
        article = Article.new(type_of: "status")
        article.title = "Line one\nLine two".encode("US-ASCII")
        expect(article.title_for_metadata).to eq("Line one Line two")
      end
    end

    it "passes differential equivalence across 1,000 generated inputs" do
      rng = Random.new(424_242)
      tokens = [
        "", " ", "  ", "\t", "\n", "\r", "\r\n", "\n\n", "\v", "\f", "\0",
        "\u00A0", "\u2000", "\u3000", "Line one", "Paragraph", "- bullet",
        "https://example.com/path?a=1&b=2", "日本語", "🎉", "café", "a\0b"
      ]

      1_000.times do |iteration|
        sample = Array.new(rng.rand(1..10)) { tokens.sample(random: rng) }.join
        expected = legacy_title_for_metadata.call(sample)
        actual = described_class.title_for_metadata(sample)
        message = "iteration #{iteration}: #{sample.inspect}"
        expect(actual).to eq(expected), message
        if defined?(Article) && Article.method_defined?(:title_for_metadata) && sample.present?
          article = Article.new(type_of: "status", title: sample)
          expect(article.title_for_metadata).to eq(expected), message
        end
      end
    end
  end

  describe ".strip_rgi_emoji (EmojiOnlyValidator & Redcarpet::Render::HTMLRouge#slugify)" do
    it "strips single, ZWJ, keycap, skin-tone, and flag RGI emojis while preserving non-RGI text",
       :aggregate_failures do
      expect(described_class.strip_rgi_emoji("🍀")).to eq("")
      expect(described_class.strip_rgi_emoji("👍🏽")).to eq("")
      expect(described_class.strip_rgi_emoji("👨‍👩‍👧‍👦")).to eq("")
      expect(described_class.strip_rgi_emoji("🏴󠁧󠁢󠁥󠁮󠁧󠁿")).to eq("")
      expect(described_class.strip_rgi_emoji("#️⃣1️⃣*️⃣")).to eq("")
      expect(described_class.strip_rgi_emoji("#\uFE0F")).to eq("#\uFE0F")
      expect(described_class.strip_rgi_emoji("#")).to eq("#")
      expect(described_class.strip_rgi_emoji("Hello 🚀 World 🎉!")).to eq("Hello  World !")

      unchanged = +"plain text without emojis"
      expect(described_class.strip_rgi_emoji(unchanged)).to equal(unchanged)

      renderer = Redcarpet::Render::HTMLRouge.new
      expect(renderer.header("Hello 🚀 World!", 2)).to include('href="#hello-world"')
    end
  end

  describe ".wcag_contrast_ratio (Color::Accessibility#low_contrast?)" do
    let(:legacy_wcag_ratio) do
      lambda do |rgb1, rgb2|
        valid = ->(s) { s.is_a?(String) && s.match?(/\A(?:[a-f0-9]{3}|[a-f0-9]{6})\z/i) }
        return unless valid.call(rgb1) && valid.call(rgb2)

        to_lum = lambda do |rgb|
          s = rgb.size == 3 ? "#{rgb}#{rgb}" : rgb
          channels = [s[0, 2], s[2, 2], s[4, 2]].map do |hex|
            v = hex.to_i(16) / 255.0
            v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055)**2.4
          end
          (0.2126 * channels[0]) + (0.7152 * channels[1]) + (0.0722 * channels[2])
        end

        l1 = to_lum.call(rgb1)
        l2 = to_lum.call(rgb2)
        l1 > l2 ? (l1 + 0.05) / (l2 + 0.05) : (l2 + 0.05) / (l1 + 0.05)
      end
    end

    it "matches WCAG 2.0 relative luminance and contrast ratio across 1,000 random color pairs" do
      expect(described_class.wcag_contrast_ratio("ffffff", "000000")).to eq(21.0)
      expect(described_class.wcag_contrast_ratio("000", "FFF")).to eq(21.0)
      expect(described_class.wcag_contrast_ratio("invalid", "ffffff")).to be_nil

      rng = Random.new(424_242)
      hex_chars = "0123456789abcdefABCDEF".chars

      1_000.times do |iteration|
        c1 = Array.new([3, 6].sample(random: rng)) { hex_chars.sample(random: rng) }.join
        c2 = Array.new([3, 6].sample(random: rng)) { hex_chars.sample(random: rng) }.join
        expected = legacy_wcag_ratio.call(c1, c2)
        actual = described_class.wcag_contrast_ratio(c1, c2)
        expect(actual).to be_within(1e-12).of(expected), "iteration #{iteration}: #{c1} vs #{c2}"
      end
    end
  end

  describe "Custom Feed & Query-Pipeline Primitives (/stories/feed pattern)" do
    describe ".activity_distinct_days_since and .activity_pageviews_since (FeedConfig.active_user?)" do
      let(:legacy_distinct_days) do
        lambda do |entries, cutoff|
          entries.filter_map do |entry|
            timestamp = entry.is_a?(Array) ? entry[1] : nil
            next unless timestamp

            dt = timestamp.to_datetime
            dt.to_date if dt >= cutoff
          rescue StandardError
            nil
          end.uniq.size
        end
      end

      let(:legacy_pageviews_since) do
        lambda do |entries, cutoff|
          entries.count do |entry|
            timestamp = entry.is_a?(Array) ? entry[1] : nil
            next false unless timestamp

            timestamp.to_datetime > cutoff
          rescue StandardError
            false
          end
        end
      end

      it "handles ISO-8601, SQL timestamps, timezone offsets, TimeWithZone, and malformed entries" do
        cutoff = Time.utc(2026, 10, 20, 12, 0, 0)
        entries = [
          [101, "2026-10-27T14:23:45Z", 30],
          [102, "2026-10-27T18:00:00.123456Z", 45],
          [103, "2026-10-26T23:30:00-04:00", 20], # Local date 2026-10-26 even though UTC is 2026-10-27 03:30
          [104, "2026-10-24 09:15:00 UTC", 15],
          [105, "2026-10-21", 10],
          [106, "2026-10-15T12:00:00Z", 10], # Older than cutoff
          [107, "not-a-timestamp"],
          [108, nil],
          "malformed-entry",
          [],
        ]

        expect(described_class.activity_distinct_days_since(entries, cutoff))
          .to eq(legacy_distinct_days.call(entries, cutoff))
        expect(described_class.activity_pageviews_since(entries, cutoff))
          .to eq(legacy_pageviews_since.call(entries, cutoff))

        # Defer non-ISO strings containing digits to Ruby fallback
        non_iso = [[101, "Oct 27, 2026 12:00:00"]]
        expect(described_class.activity_distinct_days_since(non_iso, cutoff)).to be_nil
      end

      it "passes differential equivalence across 1,000 generated activity histories" do
        rng = Random.new(424_242)
        base_time = Time.utc(2026, 10, 27, 15, 0, 0)
        cutoff_7d = base_time - 7.days
        cutoff_24h = base_time - 24.hours
        offsets = ["Z", "+00:00", "-04:00", "+05:30", "-07:00", " UTC"]

        1_000.times do |iteration|
          count = rng.rand(0..40)
          entries = Array.new(count) do
            case rng.rand(10)
            when 0
              [rng.rand(1..500), "invalid-timestamp"]
            when 1
              [rng.rand(1..500), nil]
            else
              t = base_time - rng.rand(0..(14 * 86_400)).seconds
              offset = offsets.sample(random: rng)
              iso = if offset == " UTC"
                      t.utc.strftime("%Y-%m-%d %H:%M:%S UTC")
                    elsif offset == "Z"
                      t.utc.iso8601
                    else
                      t.localtime(offset).iso8601
                    end
              [rng.rand(1..500), iso, rng.rand(5..120)]
            end
          end

          expected_days = legacy_distinct_days.call(entries, cutoff_7d)
          actual_days = described_class.activity_distinct_days_since(entries, cutoff_7d)
          expect(actual_days).to eq(expected_days), "iteration #{iteration} distinct days"

          expected_views = legacy_pageviews_since.call(entries, cutoff_24h)
          actual_views = described_class.activity_pageviews_since(entries, cutoff_24h)
          expect(actual_views).to eq(expected_views), "iteration #{iteration} pageviews"
        end
      end
    end

    describe ".dynamic_shuffle_count (Articles::Feeds::Custom#calculate_dynamic_shuffle_count)" do
      let(:legacy_shuffle_count) do
        lambda do |raw_ts, now_time, weight|
          most_recent_timestamp = raw_ts.to_datetime
          hours_since_last_view = ((now_time - most_recent_timestamp) / 1.hour).ceil
          base_shuffle_count = [21 - hours_since_last_view, 5].max
          weighted_shuffle_count = (base_shuffle_count * weight).round
          weighted_shuffle_count.clamp(5, 20)
        rescue StandardError
          5
        end
      end

      it "passes differential equivalence across 1,000 generated timestamps and shuffle weights" do
        rng = Random.new(424_242)
        now_time = Time.utc(2026, 10, 27, 16, 30, 0)

        1_000.times do |iteration|
          seconds_ago = rng.rand(-3600..(48 * 3600))
          ts_str = (now_time - seconds_ago.seconds).utc.iso8601(3)
          weight = (rng.rand * 3.0).round(3)

          expected = legacy_shuffle_count.call(ts_str, now_time, weight)
          actual = described_class.dynamic_shuffle_count(ts_str, now_time, weight)
          expect(actual).to eq(expected),
                            "iteration #{iteration}: ts=#{ts_str} weight=#{weight}"
        end
      end
    end

    describe ".weighted_shuffle (Articles::Feeds::Custom#weighted_shuffle)" do
      let(:legacy_weighted_shuffle) do
        lambda do |items, weight, randoms|
          return items if weight <= 0 || items.size <= 1

          items.each_with_index.sort_by do |_item, index|
            index + ((randoms[index] * (4 * weight)) - (2 * weight))
          end.map(&:first)
        end
      end

      it "matches legacy Ruby weighted_shuffle permutation across 1,000 generated lists" do
        rng = Random.new(424_242)

        1_000.times do |iteration|
          len = rng.rand(0..50)
          items = (1..len).map { |i| "article_#{i}" }
          weight = (rng.rand * 5.0).round(4)
          randoms = Array.new(len) { rng.rand }

          expected = legacy_weighted_shuffle.call(items, weight, randoms)
          actual = described_class.weighted_shuffle(items, weight, randoms: randoms)
          expect(actual).to eq(expected), "iteration #{iteration}: len=#{len} weight=#{weight}"
        end
      end
    end

    describe ".format_video_duration (Article#video_duration_in_minutes)" do
      let(:legacy_video_duration) do
        lambda do |seconds|
          duration = ActiveSupport::Duration.build(seconds.to_i).parts
          duration = duration.reverse_merge(seconds: 0, minutes: 0, hours: 0)
          minutes_and_seconds = format("%<minutes>02d:%<seconds>02d", duration)
          return minutes_and_seconds if duration[:hours] < 1

          "#{duration[:hours]}:#{minutes_and_seconds}"
        end
      end

      it "matches ActiveSupport::Duration formatting across edge cases and 1,000 random durations" do
        [0, 1, 9, 59, 60, 61, 323, 599, 600, 3599, 3600, 3661, 36_000, 86_399, 86_400, 90_061,
         604_800, 2_629_746, 31_556_952, nil].each do |secs|
          expected = legacy_video_duration.call(secs)
          expect(described_class.format_video_duration(secs)).to eq(expected), secs.inspect
          article = Article.new(video_duration_in_seconds: secs)
          expect(article.video_duration_in_minutes).to eq(expected), secs.inspect
        end

        expect(described_class.format_video_duration(-5)).to be_nil
        neg_article = Article.new(video_duration_in_seconds: -5)
        expect(neg_article.video_duration_in_minutes).to eq(legacy_video_duration.call(-5))

        rng = Random.new(424_242)
        1_000.times do |iteration|
          secs = rng.rand(0..200_000)
          expected = legacy_video_duration.call(secs)
          actual = described_class.format_video_duration(secs)
          expect(actual).to eq(expected), "iteration #{iteration}: secs=#{secs}"
        end
      end
    end

    describe ".sql_int_list, .sql_string_array_literal, .sql_vector_literal, and .sql_squish" do
      it "matches Rails/ActiveRecord SQL formatting across 1,000 generated inputs" do
        expect(described_class.sql_int_list([], "-1")).to eq("-1")
        expect(described_class.sql_int_list([nil, false, ""], "-1")).to eq("-1")
        expect(described_class.sql_int_list([10, nil, 20, 30], "-1")).to eq("10,20,30")
        expect(described_class.sql_string_array_literal(["ruby", "o'reilly"], "text"))
          .to eq("ARRAY['ruby','o''reilly']::text[]")
        expect(described_class.sql_vector_literal([0.1, 0.0, -1.5])).to eq("[0.1,0.0,-1.5]")
        expect(described_class.sql_squish("  SELECT   *\n\tFROM   articles \r\n WHERE id = 1  "))
          .to eq("SELECT * FROM articles WHERE id = 1")

        rng = Random.new(424_242)
        1_000.times do |iteration|
          ids = Array.new(rng.rand(0..30)) { rng.rand < 0.2 ? nil : rng.rand(1..100_000) }
          compact_ids = ids.compact_blank
          expected_ids = compact_ids.empty? ? "-1" : compact_ids.join(",")
          expect(described_class.sql_int_list(ids, "-1")).to eq(expected_ids), "iteration #{iteration}"

          floats = Array.new(rng.rand(1..16)) { ((rng.rand * 20.0) - 10.0).round(4) }
          expect(described_class.sql_vector_literal(floats)).to eq("[#{floats.join(',')}]")
        end
      end
    end

    describe ".feed_config_score_sql (FeedConfig#score_sql)" do
      include ActiveSupport::Testing::TimeHelpers

      it "matches FeedConfig#legacy_score_sql byte-for-byte across 1,000 randomized configs and user activity states" do
        rng = Random.new(424_242)
        tag_pool = %w[ruby rust javascript webdev ai beginners career devops postgres performance]
        label_pool = %w[featured_candidate staff_pick evergreen deep_dive discussion]
        lang_pool = %w[en es fr pt de ja]

        travel_to(Time.utc(2026, 10, 27, 15, 0, 0)) do
          rec_list = instance_double(RecommendedArticlesList, article_ids: [111, 222, 333])
          rec_relation = instance_double(ActiveRecord::Relation, last: rec_list)
          allow(rec_relation).to receive(:where).and_return(rec_relation)
          allow(RecommendedArticlesList).to receive(:where).and_return(rec_relation)
          native_diversity_hits = 0

          1_000.times do |iteration|
            config = FeedConfig.new(
              feed_success_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              comment_score_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              score_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              organization_follow_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              user_follow_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              follow_status_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              tag_follow_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              subforem_follow_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              label_match_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              recency_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              comment_recency_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              lookback_window_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              precomputed_selections_weight: rng.rand < 0.4 ? (rng.rand * 10.0).round(3) : 0.0,
              recent_article_suppression_rate: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              published_today_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              general_past_day_bonus_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              recently_active_past_day_bonus_weight: rng.rand < 0.6 ? (rng.rand * 10.0).round(3) : 0.0,
              recent_subforem_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              semantic_similarity_weight: rng.rand < 0.4 ? (rng.rand * 10.0).round(3) : 0.0,
              ai_disclosure_matching_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              autonomous_ai_penalty_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              featured_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              favorited_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              status_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              clickbait_score_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              compellingness_score_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              language_match_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              randomness_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              published_at_diversity_weight: rng.rand < 0.5 ? (rng.rand * 10.0).round(3) : 0.0,
              feed_lookback_hours: rng.rand < 0.5 ? rng.rand(1..300) : 0,
              recent_tag_count_min: 2,
              recent_tag_count_max: 5,
              all_time_tag_count_min: 2,
              all_time_tag_count_max: 5,
            )

            recent_views = Array.new(rng.rand(0..8)) do
              [rng.rand(100..999), (Time.current - rng.rand(1..72).hours).utc.iso8601, 30]
            end
            tags = tag_pool.sample(rng.rand(0..8), random: rng)
            labels = label_pool.sample(rng.rand(0..3), random: rng)
            embedding = rng.rand < 0.5 ? Array.new(16) { ((rng.rand * 2.0) - 1.0).round(4) } : nil

            activity_double = if rng.rand < 0.85
                                instance_double(
                                  UserActivity,
                                  recently_viewed_articles: recent_views,
                                  alltime_users: Array.new(rng.rand(0..10)) { rng.rand(1..500) },
                                  recent_users: Array.new(rng.rand(0..5)) { rng.rand < 0.2 ? nil : rng.rand(1..500) },
                                  alltime_organizations: Array.new(rng.rand(0..6)) { rng.rand(1..200) },
                                  recent_organizations: Array.new(rng.rand(0..4)) { rng.rand(1..200) },
                                  alltime_subforems: Array.new(rng.rand(0..4)) { rng.rand(1..20) },
                                  recent_subforems: Array.new(rng.rand(0..4)) { rng.rand(1..20) },
                                  relevant_tags: tags,
                                  recent_labels: labels,
                                  interest_embedding: embedding,
                                )
                              end

            ai_mode = %i[show_all minimize_ai hide_fully_autonomous].sample(random: rng)
            setting_double = instance_double(
              Users::Setting,
              minimize_ai_feed_ai?: ai_mode == :minimize_ai,
              hide_fully_autonomous_feed_ai?: ai_mode == :hide_fully_autonomous,
            )

            langs = lang_pool.sample(rng.rand(0..3), random: rng)
            user_double = Struct.new(
              :id,
              :user_activity,
              :cached_following_users_ids,
              :cached_following_organizations_ids,
              :cached_followed_tag_names,
              :cached_languages,
              :setting,
            ).new(
              42,
              activity_double,
              [10, 20],
              [100, 200],
              tags,
              langs,
              setting_double,
            )

            root_match = rng.rand < 0.6
            RequestStore.store[:subforem_id] = 1
            RequestStore.store[:root_subforem_id] = root_match ? 1 : 2
            ENV["OPTIMIZED_FEED_TAGS_QUERY"] = rng.rand < 0.5 ? "true" : nil

            seed = rng.rand(1..1_000_000)
            srand(seed)
            actual_sql = config.score_sql(user_double)
            srand(seed)
            expected_sql = config.__send__(:legacy_score_sql, user_double)

            expect(actual_sql).to eq(expected_sql), "iteration #{iteration}"

            next unless config.published_at_diversity_weight.positive?

            srand(seed)
            direct_native_sql = described_class.feed_config_score_sql(
              *config.__send__(:native_score_sql_payload, user_double),
            )
            next unless direct_native_sql

            expect(direct_native_sql).to eq(expected_sql), "iteration #{iteration} (direct native)"
            expect(direct_native_sql).to include("POWER(LEAST(ABS(")
            native_diversity_hits += 1
          end

          # The Rust kernel (not only the legacy fallback) must emit published_at_diversity_weight.
          expect(native_diversity_hits).to be > 100

          # Verify out-of-domain float transparently falls back to legacy_score_sql
          extreme_config = FeedConfig.new(feed_success_weight: 1e-7)
          minimal_user = Struct.new(
            :id,
            :user_activity,
            :cached_following_users_ids,
            :cached_following_organizations_ids,
            :cached_followed_tag_names,
          ).new(1, nil, [], [], [])
          expect(extreme_config.score_sql(minimal_user))
            .to eq(extreme_config.__send__(:legacy_score_sql, minimal_user))
        end
      ensure
        ENV.delete("OPTIMIZED_FEED_TAGS_QUERY")
        RequestStore.store.delete(:subforem_id)
        RequestStore.store.delete(:root_subforem_id)
      end
    end
  end

  describe "Markdown & Codeblock Processing Pipeline Kernels" do
    describe ".fixer_fix_all, .fixer_fix_for_preview, and .fixer_fix_for_comment (MarkdownProcessor::Fixer)" do
      let(:fixer_base) { MarkdownProcessor::Fixer::Base }

      let(:legacy_fix_all) do
        lambda do |markdown|
          next unless markdown

          markdown = fixer_base.__send__(:legacy_add_quotes_to_section, markdown, section: "title")
          markdown = fixer_base.__send__(:legacy_add_quotes_to_section, markdown, section: "description")
          markdown = fixer_base.__send__(:legacy_lowercase_published, markdown)
          markdown = fixer_base.__send__(:legacy_convert_new_lines, markdown)
          markdown = fixer_base.__send__(:legacy_split_tags, markdown)
          fixer_base.__send__(:legacy_underscores_in_usernames, markdown)
        end
      end

      let(:legacy_fix_for_preview) do
        lambda do |markdown|
          next unless markdown

          markdown = fixer_base.__send__(:legacy_add_quotes_to_section, markdown, section: "title")
          markdown = fixer_base.__send__(:legacy_add_quotes_to_section, markdown, section: "description")
          fixer_base.__send__(:legacy_underscores_in_usernames, markdown)
        end
      end

      let(:legacy_fix_for_comment) do
        lambda do |markdown|
          next unless markdown

          fixer_base.__send__(:legacy_underscores_in_usernames, markdown)
        end
      end

      it "handles edge cases and falls back cleanly on non-UTF-8 or non-plain-String inputs", :aggregate_failures do
        expect(MarkdownProcessor::Fixer::FixAll.call(nil)).to be_nil
        expect(MarkdownProcessor::Fixer::FixForPreview.call(nil)).to be_nil
        expect(MarkdownProcessor::Fixer::FixForComment.call(nil)).to be_nil

        sample = "---\r\ntitle: Hello \"DEV\"\r\ndescription: Post\r\n" \
                 "Published: true\r\ntags: #ruby #rust\r\n---\r\nHi @_dev_user_!\r\n"
        expect(described_class.fixer_fix_all(sample)).to eq(legacy_fix_all.call(sample))
        expect(MarkdownProcessor::Fixer::FixAll.call(sample)).to eq(legacy_fix_all.call(sample))
        expect(described_class.fixer_fix_for_preview(sample)).to eq(legacy_fix_for_preview.call(sample))
        expect(MarkdownProcessor::Fixer::FixForPreview.call(sample)).to eq(legacy_fix_for_preview.call(sample))
        expect(described_class.fixer_fix_for_comment(sample)).to eq(legacy_fix_for_comment.call(sample))
        expect(MarkdownProcessor::Fixer::FixForComment.call(sample)).to eq(legacy_fix_for_comment.call(sample))

        # Out-of-domain non-UTF-8 string returns nil from ForemNative and falls back to legacy_call
        ascii_input = "---\r\ntitle: Hello\r\n---\r\n@_user_".encode("US-ASCII")
        expect(described_class.fixer_fix_all(ascii_input)).to be_nil
        expect(MarkdownProcessor::Fixer::FixAll.call(ascii_input)).to eq(legacy_fix_all.call(ascii_input))
      end

      it "passes differential equivalence across 1,000 generated Markdown documents" do
        rng = Random.new(424_242)
        titles = [
          "Hello World", 'A "quoted" title', "'Already single'", '"Already double"', "Title: with colon", "日本語 🎉", ""
        ]
        descriptions = ["Short summary", 'Has "quotes" inside', "", '"Wrapped"']
        published_keys = ["published: true", "Published: false", "PUBLISHED: true", "Publiſhed: false"]
        tag_lines = ["tags: #ruby #rust #webdev", "tags: ruby, rust", "tags: #a#b", "tags:"]
        body_tokens = [
          "Hello @_dev_user_ and @_a_b_c_!",
          "`@_in_inline_code_`",
          "```ruby\n@_in_fenced_code_\n```",
          "Normal paragraph with 🚀 emojis\r\nand CRLF.",
          "---\nPublished: true\n---",
        ]

        1_000.times do |iteration|
          newline = rng.rand < 0.4 ? "\r\n" : "\n"
          front_matter = [
            "---",
            "title: #{titles.sample(random: rng)}",
            "description: #{descriptions.sample(random: rng)}",
            published_keys.sample(random: rng),
            tag_lines.sample(random: rng),
            "---",
          ].join(newline)
          body = Array.new(rng.rand(1..4)) { body_tokens.sample(random: rng) }.join(newline)
          doc = rng.rand < 0.85 ? "#{front_matter}#{newline}#{body}" : body

          expect(described_class.fixer_fix_all(doc)).to eq(legacy_fix_all.call(doc)), "FixAll iteration #{iteration}"
          expect(described_class.fixer_fix_for_preview(doc))
            .to eq(legacy_fix_for_preview.call(doc)), "FixForPreview iteration #{iteration}"
          expect(described_class.fixer_fix_for_comment(doc))
            .to eq(legacy_fix_for_comment.call(doc)), "FixForComment iteration #{iteration}"
        end
      end
    end

    describe ".preprocess_markdown_for_finalize (MarkdownProcessor::Parser#preprocess_for_finalize)" do
      let(:pure_ruby_preprocess_for_finalize) do
        lambda do |parser, content|
          content = parser.__send__(:legacy_convert_deeply_nested_links_to_html, content)
          content = parser.__send__(:legacy_convert_escaped_pipes_outside_codeblocks, content)
          content = parser.__send__(:legacy_convert_code_tags_to_triple_backticks, content)
          parser.__send__(:legacy_escape_liquid_tags_in_codeblock, content)
        end
      end

      it "detects XSS attempts, transforms markdown, and falls back on out-of-domain inputs" do
        expect(described_class.preprocess_markdown_for_finalize("hello src='data:text/html,xxx'"))
          .to eq(:xss_attempt)
        expect do
          MarkdownProcessor::Parser.new("").preprocess_for_finalize("hello src='data:text/html,xxx'")
        end.to raise_error(ArgumentError)

        ascii_md = "plain text".encode("US-ASCII")
        expect(described_class.preprocess_markdown_for_finalize(ascii_md)).to be_nil
        parser = MarkdownProcessor::Parser.new("plain text")
        expect(parser.preprocess_for_finalize(ascii_md))
          .to eq(pure_ruby_preprocess_for_finalize.call(parser, ascii_md))
      end

      it "passes differential equivalence across 1,000 generated Markdown documents" do
        rng = Random.new(424_242)
        parser = MarkdownProcessor::Parser.new("")
        fragments = [
          "Plain paragraph with [link](https://dev.to) and 日本語 🚀.\n",
          "#{' ' * 16}- Deeply nested [first](https://dev.to/a) and [second](https://dev.to/b)\n",
          "\t\t\t\t* Tab nested [item](https://example.com)\n",
          "| col1 | col2 |\n|---|---|\n| a\\|b | `c\\|d` \\\\| |\n",
          "<code>\nconst x = 1;\n</code>\n",
          "```ruby\n{% raw %}\nputs 'hi' \\|\n{% endraw %}\n```\n",
          "``inline {% what %} code`` and `single {% tag %}`\n",
          "stray ` backtick\n\n```go\nfmt.Println(\"{{ hi }}\")\n```\n",
          "stray ` before fence\n```go\nfmt.Println(\"{{ hi }}\")\n```\n",
          "> stray ` in quote\n>\n> ```go\n> x\n> ```\n",
          "stray ` cr\r\r`ok`\r",
          "~~~js\nconst s = \"src='data\";\n~~~\n",
          "src='data:text/html;base64,xxx'\n",
          "data:text/html,alert(1)\n",
        ]

        1_000.times do |iteration|
          doc = Array.new(rng.rand(1..5)) { fragments.sample(random: rng) }.join
          native_res = described_class.preprocess_markdown_for_finalize(doc)

          if parser.__send__(:legacy_xss_attempt?, doc)
            expect(native_res).to eq(:xss_attempt), "XSS iteration #{iteration}"
            expect { parser.preprocess_for_finalize(doc) }.to raise_error(ArgumentError)
          else
            expected = pure_ruby_preprocess_for_finalize.call(parser, doc)
            expect(native_res).to eq(expected), "Ready iteration #{iteration}"
            expect(parser.preprocess_for_finalize(doc)).to eq(expected), "Caller iteration #{iteration}"
          end
        end
      end
    end

    describe ".contains_unlabeled_code_blocks, .extract_unlabeled_code_blocks, and .apply_code_block_languages" do
      let(:fenced_regex) { Articles::DetectCodeBlockLanguages::FENCED_CODE_BLOCK_REGEX }

      let(:legacy_contains) do
        lambda do |markdown|
          markdown.to_s.to_enum(:scan, fenced_regex).any? do
            Regexp.last_match[:info].to_s.strip.blank?
          end
        end
      end

      let(:legacy_extract) do
        lambda do |markdown|
          markdown.to_s.to_enum(:scan, fenced_regex).filter_map do
            match = Regexp.last_match
            next if match[:info].to_s.strip.present?

            match[:code]
          end
        end
      end

      let(:legacy_apply) do
        lambda do |markdown, detected_languages|
          unlabeled_index = -1
          markdown.gsub(fenced_regex) do
            match = Regexp.last_match
            next match[0] if match[:info].to_s.strip.present?

            unlabeled_index += 1
            language = detected_languages.fetch(unlabeled_index, "plaintext")

            "#{match[:leading]}#{match[:indent]}#{match[:fence]}#{language}\n#{match[:code]}\n" \
              "#{match[:indent]}#{match[:fence]}#{match[:closing_whitespace]}"
          end
        end
      end

      it "handles edge cases, fence backtracking, NUL/Unicode whitespace info strings, and out-of-domain inputs" do
        expect(described_class.contains_unlabeled_code_blocks(nil)).to be(false)
        expect(Articles::DetectCodeBlockLanguages.contains_unlabeled_code_blocks?(nil)).to be(false)

        # 4 opening backticks + 3 closing backticks backtracks to fence="```" and info="`", which is not blank
        backtracked = "````\nputs :hi\n```"
        expect(described_class.contains_unlabeled_code_blocks(backtracked))
          .to eq(legacy_contains.call(backtracked))
        expect(described_class.extract_unlabeled_code_blocks(backtracked))
          .to eq(legacy_extract.call(backtracked))

        # Out-of-domain non-UTF-8 string returns nil from ForemNative and falls back cleanly
        ascii_md = "```\nputs :hi\n```".encode("US-ASCII")
        expect(described_class.contains_unlabeled_code_blocks(ascii_md)).to be_nil
        expect(described_class.extract_unlabeled_code_blocks(ascii_md)).to be_nil
        expect(described_class.apply_code_block_languages(ascii_md, ["ruby"])).to be_nil
        expect(Articles::DetectCodeBlockLanguages.contains_unlabeled_code_blocks?(ascii_md)).to be(true)
      end

      it "passes differential equivalence across 1,000 generated Markdown documents with fenced code blocks" do
        rng = Random.new(424_242)
        indents = ["", " ", "  ", "   ", "    "]
        fences = ["```", "````", "~~~", "~~~~"]
        infos = ["", " ", "\t", " \0 ", "\u3000", "ruby", "javascript", "python", "plaintext"]
        codes = ["puts 'hello'", "const x = 1;\nconst y = 2;", "", "```", "日本語 🚀"]
        trailing_ws = ["", " ", "\t", " \t "]
        lang_pool = %w[ruby javascript rust python go bash sql html css]

        1_000.times do |iteration|
          segments = Array.new(rng.rand(1..5)) do
            if rng.rand < 0.75
              indent = indents.sample(random: rng)
              open_fence = fences.sample(random: rng)
              close_fence = rng.rand < 0.8 ? open_fence : fences.sample(random: rng)
              info = infos.sample(random: rng)
              code = codes.sample(random: rng)
              ws = trailing_ws.sample(random: rng)
              "#{indent}#{open_fence}#{info}\n#{code}\n#{indent}#{close_fence}#{ws}"
            else
              "Paragraph #{rng.rand(1..100)} with `inline` text."
            end
          end
          doc = segments.join("\n")
          langs = Array.new(rng.rand(0..4)) { lang_pool.sample(random: rng) }

          expected_contains = legacy_contains.call(doc)
          expected_extract = legacy_extract.call(doc)
          expected_apply = legacy_apply.call(doc, langs)

          expect(described_class.contains_unlabeled_code_blocks(doc))
            .to eq(expected_contains), "contains iteration #{iteration}: #{doc.inspect}"
          expect(Articles::DetectCodeBlockLanguages.contains_unlabeled_code_blocks?(doc))
            .to eq(expected_contains), "caller contains iteration #{iteration}"
          expect(described_class.extract_unlabeled_code_blocks(doc))
            .to eq(expected_extract), "extract iteration #{iteration}: #{doc.inspect}"
          expect(described_class.apply_code_block_languages(doc, langs))
            .to eq(expected_apply), "apply iteration #{iteration}: #{doc.inspect}"
        end
      end
    end
  end

  describe "Feed Scoring, User Activity & Analytics Heatmap Kernels" do
    describe ".score_followed_tags, .score_experience_level, .score_ai_disclosure, " \
             ".score_article_for_user, and .rank_articles_for_basic_feed" do
      let(:tag_struct) { Struct.new(:name, :points) }
      let(:setting_struct) { Struct.new(:experience_level, :feed_ai_preference) }
      let(:user_decorator_struct) { Struct.new(:cached_followed_tags) }
      let(:user_struct) do
        Struct.new(:cached_following_users_ids, :cached_following_organizations_ids, :decorate, :setting)
      end
      let(:article_decorator_struct) { Struct.new(:cached_tag_list_array) }
      let(:article_struct) do
        Struct.new(
          :id, :user_id, :organization_id, :cached_tag_list,
          :experience_level_rating, :comments_count, :ai_disclosure_level
        ) do
          def organization_id? = !organization_id.nil? && organization_id != 0
          def decorate = Struct.new(:cached_tag_list_array).new((cached_tag_list || "").split(", "))
        end
      end

      it "handles edge cases, integer vs float division, nil users, and out-of-domain fallback", :aggregate_failures do
        expect(described_class.score_followed_tags("ruby, rust, ", %w[ruby rust go], [2.5, 4.0, 1.0], 1.0, 0.0))
          .to eq(6.5)
        expect(described_class.score_followed_tags("", %w[ruby], [2.5], 1.0, -0.5)).to eq(-0.5)
        expect(described_class.score_followed_tags(nil, %w[ruby], [2.5], 1.0, 0.0)).to eq(0.0)
        expect(described_class.score_followed_tags("ruby", %w[ruby], [1.0, 2.0], 1.0, 0.0)).to be_nil
        expect(described_class.score_experience_level(8, 5, 1.0)).to eq(-1.0)
        expect(described_class.score_experience_level(8.0, 5, 1.0)).to eq(-1.5)
        expect(described_class.score_experience_level(nil, 5, 1.0)).to be_nil
        expect(described_class.score_experience_level("invalid", 5, 1.0)).to be_nil
        expect(described_class.score_ai_disclosure("minimize_ai", "some_ai", -10, -25)).to eq(-10.0)
        expect(described_class.score_ai_disclosure("minimize_ai", "fully_autonomous", -10, -25)).to eq(-25.0)
        expect(described_class.score_ai_disclosure("hide_fully_autonomous", "some_ai", -10, -25)).to eq(-10.0)
        expect(described_class.score_ai_disclosure("hide_fully_autonomous", "fully_autonomous", -10, -25)).to eq(0.0)
        expect(described_class.score_ai_disclosure("show_all", "fully_autonomous", -10, -25)).to eq(0.0)
        expect(described_class.score_ai_disclosure(nil, "some_ai", -10, -25)).to eq(0.0)
        expect(described_class.score_ai_disclosure(:symbol_out_of_domain, "some_ai", -10, -25)).to be_nil

        double_only_decorate = Struct.new(:decorate).new(article_decorator_struct.new(%w[ruby rust]))
        user = user_struct.new(
          [1], [10],
          user_decorator_struct.new([tag_struct.new("ruby", 3.0), tag_struct.new("go", 2.0)]),
          setting_struct.new(5, "minimize_ai")
        )
        calc = Articles::Feeds::ArticleScoreCalculatorForUser.new(user: user)
        expect(calc.score_followed_tags(double_only_decorate)).to eq(3.0)
      end

      it "passes differential equivalence across 1,000 randomized users, articles, and feed batches" do
        rng = Random.new(424_242)
        tag_pool = %w[ruby rust javascript webdev ai beginners career devops postgres testing]
        ai_prefs = ["show_all", "minimize_ai", "hide_fully_autonomous", nil]
        ai_levels = ["none", "some_ai", "fully_autonomous", nil]

        1_000.times do |iteration|
          has_user = rng.rand < 0.9
          int_mode = iteration.even?
          followed_tags = Array.new(rng.rand(0..6)) do
            pts = int_mode ? rng.rand(1..2).to_f : ((rng.rand * 10.0) - 2.0).round(2)
            tag_struct.new(tag_pool.sample(random: rng), pts)
          end
          user_xp = rng.rand < 0.7 ? rng.rand(1..10) : ((rng.rand * 9.0) + 1.0).round(1)
          setting = rng.rand < 0.9 ? setting_struct.new(user_xp, ai_prefs.sample(random: rng)) : nil
          user = if has_user
                   user_struct.new(
                     Array.new(rng.rand(0..8)) { rng.rand(1..30) }, Array.new(rng.rand(0..5)) { rng.rand(1..15) },
                     user_decorator_struct.new(followed_tags), setting
                   )
                 end
          config = if int_mode
                     {}
                   else
                     {
                       comment_weight: (rng.rand * 1.5).round(2), followed_user_score: rng.rand(1..5),
                       xp_level_weight: rng.rand < 0.5 ? 1 : (rng.rand * 2.0).round(2),
                       not_followed_user_score: rng.rand < 0.3 ? -1 : 0, followed_org_score: rng.rand(1..4),
                       followed_tag_weight: rng.rand < 0.5 ? 1 : (rng.rand * 2.0).round(2),
                       not_followed_tag_score: rng.rand < 0.3 ? -0.5 : 0, not_followed_org_score: 0,
                       some_ai_penalty: -rng.rand(5..15), fully_autonomous_penalty: -rng.rand(15..35)
                     }
                   end
          calc = Articles::Feeds::ArticleScoreCalculatorForUser.new(user: user, config: config)
          exp_feed = Articles::Feeds::LargeForemExperimental.new(user: user)
          exp_feed.instance_variable_set(:@article_score_applicator, calc)
          basic_feed = Articles::Feeds::Basic.new(user: user)
          basic_feed.instance_variable_set(:@article_score_applicator, calc)
          articles = Array.new(rng.rand(1..40)) do |idx|
            tags_str = rng.rand < 0.15 ? nil : tag_pool.sample(rng.rand(0..4), random: rng).join(", ")
            art_xp = rng.rand < 0.7 ? rng.rand(1..10) : ((rng.rand * 9.0) + 1.0).round(1)
            article_struct.new(
              idx + 1, rng.rand(1..35), rng.rand < 0.4 ? rng.rand(0..15) : nil,
              tags_str, art_xp, rng.rand(0..50), ai_levels.sample(random: rng)
            )
          end
          sample_article = articles.first
          base_pts = rng.rand(0..10)
          actual_single = exp_feed.score_single_article(sample_article, base_article_points: base_pts)
          expected_single = exp_feed.__send__(
            :legacy_score_single_article, sample_article, base_article_points: base_pts
          )
          expect(actual_single).to be_within(1e-12).of(expected_single), "single score iteration #{iteration}"
          next unless has_user

          expect(calc.rank_for_basic_feed(articles).map(&:id))
            .to eq(basic_feed.__send__(:legacy_rank_articles, articles).map(&:id)), "basic rank iteration #{iteration}"
        end
      end
    end

    describe ".filter_tracked_article_ids, .aggregate_recent_activity_metadata, and .order_subforem_ids" do
      let(:article_row_struct) do
        Struct.new(:cached_tag_list, :cached_label_list, :organization_id, :user_id, :subforem_id) do
          def decorate
            tags = cached_tag_list.is_a?(Array) ? cached_tag_list : (cached_tag_list || "").split(", ")
            Struct.new(:cached_tag_list_array).new(tags)
          end
        end
      end

      it "filters tracked pageviews, aggregates metadata, and orders subforems across 1,000 randomized histories" do
        expect(described_class.filter_tracked_article_ids([[10, "2026-10-27T10:00:00Z", 45], [20, nil, 29]], 29))
          .to eq([10])
        expect(described_class.filter_tracked_article_ids(["invalid"], 29)).to be_nil
        expect(described_class.order_subforem_ids([10, 20, 10], [20, 30], [40, 10, 20, 30, 50]))
          .to eq([20, 30, 10, 40, 50])
        expect(described_class.order_subforem_ids(["invalid"], [1], [1])).to be_nil
        rng = Random.new(424_242)
        tag_pool = %w[ruby rust javascript webdev ai beginners career devops postgres testing]
        label_pool = %w[l1 l2 l3 l4 l5 l6 l7 l8]

        1_000.times do |iteration|
          store = Array.new(rng.rand(0..25)) { [rng.rand(1..500), "2026-10-27T12:00:00Z", rng.rand(0..90)] }
          expect(described_class.filter_tracked_article_ids(store, 29))
            .to eq(store.filter_map { |id, _ts, secs| id if secs > 29 }), "filter iteration #{iteration}"
          rows = Array.new(rng.rand(0..15)) do
            tags = if rng.rand < 0.2
                     tag_pool.sample(rng.rand(0..3), random: rng)
                   else
                     rng.rand < 0.15 ? nil : tag_pool.sample(rng.rand(0..4), random: rng).join(", ")
                   end
            article_row_struct.new(
              tags, rng.rand < 0.2 ? nil : label_pool.sample(rng.rand(0..4), random: rng),
              rng.rand < 0.4 ? nil : rng.rand(1..20), rng.rand < 0.2 ? nil : rng.rand(1..50),
              rng.rand < 0.3 ? nil : rng.rand(1..10)
            )
          end
          actual_agg = described_class.aggregate_recent_activity_metadata(
            rows.map(&:cached_tag_list), rows.map(&:cached_label_list),
            rows.map(&:organization_id), rows.map(&:user_id), rows.map(&:subforem_id), 5
          )
          expected_agg = [
            rows.map { |a| a.decorate.cached_tag_list_array }.flatten.uniq.compact,
            rows.map(&:cached_label_list).flatten.uniq.compact.first(5),
            rows.map(&:organization_id).uniq.compact, rows.map(&:user_id).uniq.compact, rows.filter_map(&:subforem_id)
          ]
          expect(actual_agg).to eq(expected_agg), "aggregate iteration #{iteration}"

          recent_sub = Array.new(rng.rand(0..15)) { rng.rand(1..12) }
          followed_sub = Array.new(rng.rand(0..8)) { rng.rand(1..12) }
          discoverable_sub = (1..12).to_a.sample(rng.rand(0..12), random: rng)
          scores = Hash.new(0)
          recent_sub.each { |id| scores[id] += 1 }
          followed_sub.each { |id| scores[id] += 10 }
          activity_ids = scores.keys.sort { |a, b| scores[b] <=> scores[a] }
          expect(described_class.order_subforem_ids(recent_sub, followed_sub, discoverable_sub))
            .to eq(activity_ids + (discoverable_sub - activity_ids)), "order_subforem_ids iteration #{iteration}"
        end
      end
    end

    describe ".build_activity_heatmap_payload (UserActivityHeatmapService#build_payload)" do
      let(:user_stub) { Struct.new(:id).new(42) }

      it "matches UserActivityHeatmapService#legacy_build_payload across Date/String keys and 1,000 random windows" do
        service = UserActivityHeatmapService.new(user_stub, end_date: Date.new(2026, 3, 15), days: 30)
        articles = { Date.new(2026, 3, 10) => 2, Date.new(2026, 3, 15) => 1 }
        comments = { "2026-03-10" => 3, "2026-03-12" => 4 }
        reactions = { Date.new(2026, 3, 15) => 5 }

        allow(service).to receive_messages(
          articles_by_day: articles, comments_by_day: comments, reactions_by_day: reactions,
        )
        expect(service.__send__(:build_payload))
          .to eq(service.__send__(:legacy_build_payload, articles, comments, reactions))
        expect(
          described_class.build_activity_heatmap_payload("2026-03-01", "2026-03-05", { "March 1, 2026" => 1 }, {}, {}),
        ).to be_nil

        rng = Random.new(424_242)
        1_000.times do |iteration|
          end_date = Date.new(2024, 1, 1) + rng.rand(0..900)
          days = rng.rand(1..366)
          start_date = end_date - (days - 1)
          svc = UserActivityHeatmapService.new(user_stub, end_date: end_date, days: days)

          art_map = Array.new(rng.rand(0..20)).to_h { [start_date + rng.rand(-1..days), rng.rand(1..10)] }
          com_map = Array.new(rng.rand(0..20)).to_h { [start_date + rng.rand(-1..days), rng.rand(1..20)] }
          react_map = Array.new(rng.rand(0..20)).to_h { [start_date + rng.rand(-1..days), rng.rand(1..30)] }

          actual = described_class.build_activity_heatmap_payload(
            start_date.iso8601, end_date.iso8601, art_map, com_map, react_map
          )
          expected = svc.__send__(:legacy_build_payload, art_map, com_map, react_map)
          expect(actual).to eq(expected), "heatmap iteration #{iteration}"
        end
      end
    end

    describe ".link_heading_anchor_fragments (AgentSessionRenderers::HeadingAnchors#link_fragments)" do
      it "matches HeadingAnchors#legacy_link_fragments across entities, percent-encoding, and 1,000 random HTML docs" do
        anchors = AgentSessionRenderers::HeadingAnchors.new("agent-session-7-3")
        anchors.register("Getting Started")
        anchors.register("FAQ &amp; Troubleshooting")
        anchors.register("Überblick")
        anchors.register("Quote &quot;Test&quot;")

        edge_cases = [
          "",
          "Plain text without links",
          '<a href="#">Empty fragment</a> <a href="#unclosed>no quote',
          '<a href="#getting-started">Go</a> <a href="#faq--troubleshooting">FAQ</a>',
          '<a href="#%C3%BCberblick">Percent</a> <a href="#Getting-Started">Case</a>',
          '<a href="#quote-&quot;test&quot;">Entity</a> <a href="#missing">Missing</a>',
          '<a href="https://example.com/#getting-started">External</a>',
        ]
        edge_cases.each do |html|
          expect(anchors.link_fragments(html)).to eq(anchors.__send__(:legacy_link_fragments, html)), html.inspect
        end

        # Out-of-domain inputs return nil in ForemNative and fall back transparently in HeadingAnchors
        expect(described_class.link_heading_anchor_fragments('<a href="#&#xD800;">x</a>', { "a" => "b" })).to be_nil
        expect(described_class.link_heading_anchor_fragments('<a href="#%FF%FE">x</a>', { "a" => "b" })).to be_nil
        expect(described_class.link_heading_anchor_fragments('<a href="#Ⓐ">x</a>', { "a" => "b" })).to be_nil
        expect(anchors.link_fragments('<a href="#Ⓐ">x</a>'))
          .to eq(anchors.__send__(:legacy_link_fragments, '<a href="#Ⓐ">x</a>'))

        rng = Random.new(424_242)
        headings_pool = [
          "Getting Started", "FAQ &amp; Troubleshooting", "What&#39;s New in v2.0?",
          "Überblick über Café", "Call <code>run()</code>", "Section_One", "日本語の見出し"
        ]
        href_candidates = [
          "getting-started", "Getting-Started", "faq--troubleshooting", "whats-new-in-v20",
          "%C3%BCberblick-%C3%BCber-caf%C3%A9", "überblick-über-café", "call-run", "call-run-1",
          "section_one", "missing-slug", "faq-&amp;-troubleshooting", ""
        ]

        1_000.times do |iteration|
          inst = AgentSessionRenderers::HeadingAnchors.new("agent-session-#{rng.rand(1..50)}-#{rng.rand(1..20)}")
          rng.rand(0..6).times { inst.register(headings_pool.sample(random: rng)) }

          parts = Array.new(rng.rand(1..8)) do
            frag = href_candidates.sample(random: rng)
            rng.rand < 0.7 ? %(<a href="##{frag}">Link</a>) : %(<p>Text href="not-frag"</p>)
          end
          html = parts.join(" ")

          ids_map = inst.instance_variable_get(:@ids_by_slug)
          native_out = described_class.link_heading_anchor_fragments(html, ids_map)
          legacy_out = inst.__send__(:legacy_link_fragments, html)
          expect(native_out).to eq(legacy_out), "link_fragments iteration #{iteration}: #{html.inspect}"
          expect(inst.link_fragments(html)).to eq(legacy_out)
        end
      end
    end

    describe ".scrub_sensitive_text & .scrub_agent_session_messages (AgentSessionParsers::SensitiveDataScrubber)" do
      let(:pattern_samples) do
        [
          "AKIAIOSFODNN7EXAMPLE",
          "A3T9IOSFODNN7EXAMPLE",
          "aws_secret='aB3/eF6+iJ9=mN2/qR5+uV8=yZ1/cD4+gH7=kL0/' ",
          "amzn.mws.01234567-89ab-cdef-0123-456789abcdef",
          "da2-a1b2c3d4e5f60718293a4b5c6d",
          "AIzaA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r",
          "ya29.a0AfH6SMBx1234567890_abcdef-GHIJKL",
          '"type" : "service_account"',
          "ghp_#{'A1b2C3d4E5f6' * 3}",
          "github_pat_#{'a' * 22}_#{'b' * 29}_#{'c' * 29}",
          "github_pat_#{'a' * 22}_#{'*' * 35}",
          "glpat-#{'aB1-_' * 4}",
          "ATBB#{'a1B2c3D4' * 4}",
          "circle-token = #{'a1b2c3d4' * 5}",
          "travis-token: #{'a1b2c3d4e5f6' * 2}",
          "HEROKU_API_KEY='01234567-89ab-cdef-0123-456789abcdef'",
          "heroku_token: 01234567-89ab-cdef-0123-456789abcdef",
          "vercel_#{'a1b2c3d4' * 3}",
          "netlify_#{'a1b2c3d4' * 5}",
          "sk_live_#{'a1b2c3d4e5' * 2}",
          "pk_live_#{'a1b2c3d4e5' * 2}",
          "rk_live_#{'a1b2c3d4e5' * 2}",
          "access_token$production$#{'a1b2' * 4}$#{'c3d4' * 8}",
          "sq0atp-#{'a1b2c3d4e5f' * 2}",
          "sq0csp-#{'a1b2c3d4e5' * 4}abc",
          %w[xoxb 1234567890 abcdef ghijklmno].join("-"),
          "https://hooks.slack.com/services/T12345678/B12345678/a1B2c3D4e5F6",
          "M#{'a1B2c3D4' * 3}.ab_12-.#{'x9Y8z7_' * 4}",
          "SK#{'0123456789abcdef' * 2}",
          "SG.#{'a1b2c3d4e5f' * 2}.#{'a1b2c3d4e5' * 4}abc",
          "Mailgun key-#{'a1b2c3d4' * 4}",
          "sk-#{'a1b2c3d4e5' * 2}T3BlbkFJ#{'f6g7h8i9j0' * 2}",
          "sk-proj-#{'a1b2c3d4e5' * 4}",
          "sk-ant-#{'a1b2c3d4e5' * 4}",
          "hf_#{'a1b2c3d4e5' * 3}abcd",
          %w[amqp:// testuser:testpass @example.com:5672/vhost].join,
          "jdbc:postgresql://db.example.com:5432/mydb",
          "https://my-app-123.firebaseio.com",
          "AAAA1234567:#{'a1b2c3d4e5' * 14}",
          ["-----BEGIN", "RSA PRIVATE", "KEY-----"].join(" "),
          ["-----BEGIN", "DSA PRIVATE", "KEY-----"].join(" "),
          ["-----BEGIN", "EC PRIVATE", "KEY-----"].join(" "),
          ["-----BEGIN", "OPENSSH PRIVATE", "KEY-----"].join(" "),
          ["-----BEGIN", "PGP PRIVATE KEY", "BLOCK-----"].join(" "),
          ["-----BEGIN", "PRIVATE", "KEY-----"].join(" "),
          "Bearer #{'a1b2c3d4e5.f6g7h8i9_' * 2}",
          "Basic YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXo=",
          %w[eyJhbGciOiJIUzI1NiJ9 eyJ1c2VyX2lkIjoxfQ abc123def456_ghi789].join("."),
          "api_key = '#{'0123456789abcdef' * 2}'",
          "password: \"#{'aB3+cD4/' * 5}==\"",
          "/Users/johnsmith/.ssh/config and /home/alice/app and C:\\Users\\bob\\key",
          "Contact alice.smith+dev@example.com or support@example.org",
          "Server at 192.168.1.1 or 10.0.0.255 (not 999.1.2.3)",
          "ssh deploy_user@example.com",
        ]
      end

      it "matches SensitiveDataScrubber across all 51 patterns, fallbacks, and 1,000 randomized transcripts",
         :aggregate_failures do
        scrubber_cls = AgentSessionParsers::SensitiveDataScrubber
        modes = [false, true]

        pattern_samples.each do |sample|
          modes.each do |tool_out|
            inst = scrubber_cls.new({})
            expected_text = inst.__send__(:legacy_scrub_text, sample.dup, tool_output: tool_out)
            expected_counts = inst.instance_variable_get(:@redaction_counts).to_a

            actual_text, actual_counts = described_class.scrub_sensitive_text_with_counts(sample, tool_output: tool_out)
            expect(actual_text).to eq(expected_text), "sample=#{sample.inspect} tool_output=#{tool_out}"
            expect(actual_counts).to eq(expected_counts), "counts sample=#{sample.inspect} tool_output=#{tool_out}"
            expect(described_class.scrub_sensitive_text(sample, tool_output: tool_out)).to eq(expected_text)
          end
        end

        # Out-of-domain non-ASCII word boundaries defer to legacy_scrub_text transparently
        expect(described_class.scrub_sensitive_text("🎉alice@example.com")).to be_nil
        expect(described_class.scrub_sensitive_text("192.168.1.1🎉")).to be_nil
        fallback_data = {
          "messages" => [
            { "role" => "assistant", "content" => [
              { "type" => "text", "text" => "🎉alice@example.com and AKIAIOSFODNN7EXAMPLE" },
              { "type" => "tool_call", "input" => 12_345, "output" => "192.168.1.1🎉" },
            ] },
          ]
        }
        actual_fb = scrubber_cls.scrub(fallback_data)
        fb_inst = scrubber_cls.new(fallback_data)
        expected_fb = fb_inst.__send__(:legacy_scrub, fb_inst.instance_variable_get(:@data)["messages"])
        expect(actual_fb.scrubbed_data).to eq(expected_fb.scrubbed_data)
        expect(actual_fb.redactions).to eq(expected_fb.redactions)

        pure_ruby_scrub = lambda do |payload|
          inst = scrubber_cls.new(payload)
          data = inst.instance_variable_get(:@data)
          (data["messages"] || []).each do |msg|
            (msg["content"] || []).each do |block|
              is_tool = block["type"] == "tool_call"
              block["text"] = inst.__send__(:legacy_scrub_text, block["text"], tool_output: false) if block["text"]
              if block["input"]
                block["input"] = inst.__send__(:legacy_scrub_text, block["input"].to_s, tool_output: is_tool)
              end
              if block["output"]
                block["output"] = inst.__send__(:legacy_scrub_text, block["output"].to_s, tool_output: true)
              end
            end
          end
          counts = inst.instance_variable_get(:@redaction_counts)
          redactions = counts.sort_by { |_, count| -count }.map do |name, count|
            scrubber_cls::Redaction.new(pattern_name: name, match_count: count)
          end
          scrubber_cls::Result.new(scrubbed_data: data, redactions: redactions)
        end

        rng = Random.new(424_242)
        filler = ["Normal log line", "Checking config", "Running bundle exec rspec", "Status 200 OK", "No secrets"]
        1_000.times do |iteration|
          messages = Array.new(rng.rand(1..5)) do |m_idx|
            blocks = Array.new(rng.rand(1..4)) do
              is_tool = rng.rand < 0.4
              chunks = Array.new(rng.rand(1..3)) do
                rng.rand < 0.45 ? pattern_samples.sample(random: rng) : filler.sample(random: rng)
              end
              text_str = chunks.join(" | ")
              if is_tool
                out_str = pattern_samples.sample(random: rng)
                { "type" => "tool_call", "name" => "Bash", "input" => text_str, "output" => out_str }
              else
                { "type" => "text", "text" => text_str }
              end
            end
            { "index" => m_idx, "role" => m_idx.even? ? "user" : "assistant", "content" => blocks }
          end

          payload = { "messages" => messages, "metadata" => {} }
          actual_res = scrubber_cls.scrub(payload)
          expected_res = pure_ruby_scrub.call(payload)

          expect(actual_res.scrubbed_data).to eq(expected_res.scrubbed_data), "scrubbed_data iteration #{iteration}"
          expect(actual_res.redactions).to eq(expected_res.redactions), "redactions iteration #{iteration}"
        end
      end
    end

    describe "Html::Parser & Mentions::CreateAll Kernels" do
      it "matches legacy Html::Parser and Mentions::CreateAll across edge cases and 1,000 randomized documents",
         :aggregate_failures do
        # Out-of-domain inputs return nil from ForemNative and fall back cleanly to legacy_*
        out_of_domain_samples = [
          "<TABLE><tr><td>cell</td></tr></TABLE>",
          '<div class="high&#108;ight"><pre><code>x</code></pre></div>',
          "<div class='highlight'><pre><code>x</code></pre></div>",
          '<p><img src="https://dev.to/a&quot;b.png"></p>',
        ]

        out_of_domain_samples.each do |sample|
          expect(described_class.add_control_class_to_codeblock(sample)).to be_nil
          expect(described_class.add_control_panel_to_codeblock(sample)).to be_nil
          expect(described_class.wrap_all_tables(sample)).to be_nil
          expect(described_class.remove_empty_paragraphs(sample)).to be_nil
          expect(described_class.wrap_all_images_in_links(sample)).to be_nil
        end

        expect(described_class.remove_empty_paragraphs("<div><p> </p></div>")).to be_nil

        table_sample = "<TABLE><tr><td>cell</td></tr></TABLE>"
        entity_highlight = '<div class="high&#108;ight"><pre><code>x</code></pre></div>'
        single_quote_highlight = "<div class='highlight'><pre><code>x</code></pre></div>"
        nested_empty_p = "<div><p> </p></div>"
        quoted_img = '<p><img src="https://dev.to/a&quot;b.png"></p>'

        expect(Html::Parser.new(table_sample).wrap_all_tables.html)
          .to eq(Html::Parser.new(table_sample).__send__(:legacy_wrap_all_tables))
        expect(Html::Parser.new(entity_highlight).add_control_class_to_codeblock.html)
          .to eq(Html::Parser.new(entity_highlight).__send__(:legacy_add_control_class_to_codeblock))
        expect(Html::Parser.new(single_quote_highlight).add_control_panel_to_codeblock.html)
          .to eq(Html::Parser.new(single_quote_highlight).__send__(:legacy_add_control_panel_to_codeblock))
        expect(Html::Parser.new(nested_empty_p).remove_empty_paragraphs.html)
          .to eq(Html::Parser.new(nested_empty_p).__send__(:legacy_remove_empty_paragraphs))
        expect(Html::Parser.new(quoted_img).wrap_all_images_in_links.html)
          .to eq(Html::Parser.new(quoted_img).__send__(:legacy_wrap_all_images_in_links))

        expect(described_class.add_control_class_to_codeblock(nil)).to be_nil
        expect(described_class.add_control_panel_to_codeblock(123)).to be_nil
        expect(described_class.wrap_all_tables("<TABLE></TABLE>")).to be_nil
        expect(described_class.remove_empty_paragraphs("<div><p></p></div>")).to be_nil
        expect(described_class.wrap_all_images_in_links(nil)).to be_nil
        expect(described_class.unescape_raw_tag_in_codeblocks(nil)).to be_nil
        expect(described_class.extract_mention_usernames(nil)).to be_nil
        expect(described_class.wrap_mentions_with_links("<p>@alice</p>", nil, "https://dev.to")).to be_nil
        expect(described_class.extract_mentioned_usernames(nil)).to eq([])
        expect(described_class.extract_mentioned_usernames(123)).to be_nil

        blocks_pool = [
          "<p>Hello @alice and @bob_2, check emails test@example.com!</p>",
          "<p>   </p>",
          "<p></p>",
          "<p><span>keep</span></p>",
          '<p><img src="https://dev.to/img1.png" alt="one" width="100"></p>',
          '<p><a href="https://example.com"><img src="https://dev.to/linked.png" alt="linked"></a></p>',
          '<p><img src="https://dev.to/first.png"> and <img src="https://dev.to/second.png" loading="lazy"></p>',
          "<table>\n<thead><tr><th>A</th></tr></thead>\n<tbody><tr><td>@charlie</td></tr></tbody>\n</table>",
          '<div class="highlight"><pre class="highlight ruby"><code>puts "@not_a_mention"</code></pre></div>',
          '<div class="highlight"><pre class="highlight liquid"><code>' \
          '<span class="p">{</span><span class="o">----%</span>' \
          '<span class="w"> </span><span class="nt">raw</span><span class="w"> </span>' \
          '<span class="o">%----</span><span class="p">}</span>' \
          '</code></pre></div>',
          '<div class="highlight"><pre class="highlight plaintext"><code>{----% endraw %----}</code></pre></div>',
          "<blockquote><p>Quoted @dave and <code>@inline_code</code> in text</p></blockquote>",
          "<ul>\n<li>Item @eve</li>\n<li>Item <a href=\"/frank\">@frank</a>\n</li>\n</ul>",
        ]

        user_pool = %w[alice bob_2 charlie dave eve frank grace]
        notifiable_stub = Struct.new(:processed_html).new("")
        mentions_service = Mentions::CreateAll.new(notifiable_stub)
        base_url = "#{ApplicationConfig['APP_PROTOCOL']}#{Settings::General.app_domain}"

        user_relation = Class.new do
          def initialize(values)
            @values = values
          end

          def pluck(_column)
            @values
          end
        end

        rng = Random.new(424_242)
        1_000.times do |iteration|
          fragment = Array.new(rng.rand(1..6)) { blocks_pool.sample(random: rng) }.join("\n")
          existing_users = user_pool.sample(rng.rand(0..5), random: rng)
          allow(User).to receive(:find_by) { |args| existing_users.include?(args[:username]) ? :user : nil }
          allow(User).to receive(:where) do |args|
            matched = Array(args[:username]).select { |username| existing_users.include?(username) }
            user_relation.new(matched)
          end

          # Individual primitives parity
          expect(described_class.add_control_class_to_codeblock(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_add_control_class_to_codeblock)),
                "add_control_class_to_codeblock iter #{iteration}"

          expect(described_class.add_control_panel_to_codeblock(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_add_control_panel_to_codeblock)),
                "add_control_panel_to_codeblock iter #{iteration}"

          expect(described_class.wrap_all_tables(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_wrap_all_tables)),
                "wrap_all_tables iter #{iteration}"

          expect(described_class.remove_empty_paragraphs(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_remove_empty_paragraphs)),
                "remove_empty_paragraphs iter #{iteration}"

          expect(described_class.wrap_all_images_in_links(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_wrap_all_images_in_links)),
                "wrap_all_images_in_links iter #{iteration}"

          expect(described_class.unescape_raw_tag_in_codeblocks(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_unescape_raw_tag_in_codeblocks)),
                "unescape_raw_tag_in_codeblocks iter #{iteration}"

          wrapped_mentions = described_class.wrap_mentions_with_links(fragment, existing_users, base_url)
          expect(wrapped_mentions)
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_wrap_mentions_with_links)),
                "wrap_mentions_with_links iter #{iteration}"

          notifiable_stub.processed_html = wrapped_mentions
          expect(described_class.extract_mentioned_usernames(wrapped_mentions))
            .to eq(mentions_service.__send__(:legacy_extract_usernames_from_mentions_in_text)),
                "extract_mentioned_usernames iter #{iteration}"

          # End-to-end Html::Parser pipeline chain parity
          native_chain = Html::Parser.new(fragment.dup)
            .wrap_all_images_in_links
            .add_control_class_to_codeblock
            .add_control_panel_to_codeblock
            .wrap_all_tables
            .remove_empty_paragraphs
            .unescape_raw_tag_in_codeblocks
            .wrap_mentions_with_links
            .html

          legacy_parser = Html::Parser.new(fragment.dup)
          legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_wrap_all_images_in_links))
          legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_add_control_class_to_codeblock))
          legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_add_control_panel_to_codeblock))
          legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_wrap_all_tables))
          legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_remove_empty_paragraphs))
          if legacy_parser.html.present?
            legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_unescape_raw_tag_in_codeblocks))
          end
          if legacy_parser.html.present?
            legacy_parser.__send__(:html=, legacy_parser.__send__(:legacy_wrap_mentions_with_links))
          end

          expect(native_chain).to eq(legacy_parser.html), "pipeline chain iter #{iteration}"
        end
      end
    end

    describe ".postprocess_rendered_html (MarkdownProcessor::Parser & Html::Parser pipeline)" do
      it "matches legacy outbound link, list, video, fullscreen, and fused pipelines across " \
         "1,000 randomized documents", :aggregate_failures do
        app_domain = Settings::General.app_domain
        base_url = "#{ApplicationConfig['APP_PROTOCOL']}#{app_domain}"
        md_parser = MarkdownProcessor::Parser.new("")
        html_parser = Html::Parser.new("")
        action_html = html_parser.fullscreen_action_html

        # Out-of-domain samples return nil from ForemNative and fall back cleanly to legacy_*
        out_of_domain_samples = [
          '<p><a href="javascript:alert(1)">bad</a></p>',
          '<p><a href="data:text/html,hi">bad</a></p>',
          "<VIDEO src='a.mp4'></VIDEO>",
          "<div class='highlight__panel'>x</div>",
          "<ul><li><br></li></ul>",
          "<p>a</p><p>b</p>\n",
        ]
        out_of_domain_samples.each do |sample|
          expect(described_class.postprocess_rendered_html(sample, app_domain: app_domain,
                                                                   fullscreen_action_html: action_html,
                                                                   existing_usernames: [],
                                                                   base_url: base_url)).to be_nil
        end
        expect(
          described_class.add_target_blank_to_outbound_links(
            '<p><a href="javascript:alert(1)">bad</a></p>',
            app_domain,
          ),
        ).to be_nil
        expect(described_class.enforce_gif_like_videos("<VIDEO src='a.mp4'></VIDEO>")).to be_nil
        expect(described_class.add_fullscreen_button_to_panel("<div class='highlight__panel'>x</div>",
                                                              action_html)).to be_nil

        many_tokens = Array.new(64) { |idx| "tok#{idx}" }
        rel_html = "<p><a href=\"https://example.com\" rel=\"#{many_tokens.join(' ')} tok0 noopener\">ext</a></p>"
        expect(described_class.add_target_blank_to_outbound_links(rel_html, app_domain))
          .to eq(md_parser.__send__(:legacy_add_target_blank_to_outbound_links, rel_html, app_domain))

        # Legacy fallback equivalence on out-of-domain inputs
        js_link = '<p><a href="javascript:alert(1)">bad</a></p>'
        expect(md_parser.__send__(:add_target_blank_to_outbound_links, js_link))
          .to eq(md_parser.__send__(:legacy_add_target_blank_to_outbound_links, js_link, app_domain))

        upper_video = "<VIDEO src='a.mp4'></VIDEO>"
        expect(Html::Parser.new(upper_video).enforce_gif_like_videos.html)
          .to eq(Html::Parser.new(upper_video).__send__(:legacy_enforce_gif_like_videos))

        single_quote_panel = "<div class='highlight__panel'>x</div>"
        expect(Html::Parser.new(single_quote_panel).add_fullscreen_button_to_panel.html)
          .to eq(Html::Parser.new(single_quote_panel).__send__(:legacy_add_fullscreen_button_to_panel, action_html))

        blocks_pool = [
          "<p>Plain text :joy: with @alice and @bob_2, email test@example.com</p>",
          '<p><a href="https://github.com/forem">GitHub</a> and ' \
          '<a href="https://example.com" rel="nofollow">Ext</a></p>',
          "<p><a href=\"https://#{app_domain}/post?a=1&amp;b=2\">Internal</a> and <a href=\"/t/ruby\">Rel</a></p>",
          "<ul>\n<li>Item 1<br>continued</li>\n<li>Item 2</li>\n</ul>",
          '<p><video src="https://example.com/clip.mp4"></video></p>',
          '<p><video src="https://example.com/clip2.mp4" controls="controls" preload="auto"></video></p>',
          '<p><img src="https://example.com/pic.png" alt="pic"></p>',
          %(<div class="highlight"><pre class="highlight ruby"><code>puts ":smile:" # @alice\n</code></pre></div>),
          '<div class="highlight"><pre class="highlight liquid"><code>' \
          '<span class="p">{</span><span class="o">----%</span>' \
          '<span class="w"> </span><span class="nt">raw</span><span class="w"> </span>' \
          '<span class="o">%----</span><span class="p">}</span>' \
          '</code></pre></div>',
          "<table>\n<thead>\n<tr>\n<th>Col</th>\n</tr>\n</thead>\n" \
          "<tbody>\n<tr>\n<td>@charlie</td>\n</tr>\n</tbody>\n</table>",
          "<p></p>",
          "<p>Trailing UTF-8 🚀 日本語</p>",
        ]

        user_pool = %w[alice bob_2 charlie dave]
        user_relation = Class.new do
          def initialize(values)
            @values = values
          end

          def pluck(_column)
            @values
          end
        end

        rng = Random.new(424_242)
        1_000.times do |iteration|
          fragment = "#{Array.new(rng.rand(1..5)) { blocks_pool.sample(random: rng) }.join("\n")}\n"
          existing_users = user_pool.sample(rng.rand(0..4), random: rng)
          allow(User).to receive(:find_by) { |args| existing_users.include?(args[:username]) ? :user : nil }
          allow(User).to receive(:where) do |args|
            matched = Array(args[:username]).select { |username| existing_users.include?(username) }
            user_relation.new(matched)
          end

          # Tier 1 primitives parity
          expect(described_class.add_target_blank_to_outbound_links(fragment, app_domain))
            .to eq(md_parser.__send__(:legacy_add_target_blank_to_outbound_links, fragment, app_domain)),
                "add_target_blank_to_outbound_links iter #{iteration}"

          expect(described_class.enforce_gif_like_videos(fragment))
            .to eq(Html::Parser.new(fragment.dup).__send__(:legacy_enforce_gif_like_videos)),
                "enforce_gif_like_videos iter #{iteration}"

          with_panel = described_class.add_control_panel_to_codeblock(fragment)
          expect(described_class.add_fullscreen_button_to_panel(with_panel, action_html))
            .to eq(Html::Parser.new(with_panel.dup).__send__(:legacy_add_fullscreen_button_to_panel, action_html)),
                "add_fullscreen_button_to_panel iter #{iteration}"

          # Tier 2 fused postprocess_rendered_html parity vs full legacy chain
          legacy_out = md_parser.__send__(:legacy_add_target_blank_to_outbound_links, fragment, app_domain)
          lp = Html::Parser.new(legacy_out)
          lp.remove_nested_linebreak_in_list
          lp.__send__(:html=, Nokogiri::HTML.fragment(lp.html).to_html)
          lp.__send__(:html=, lp.__send__(:legacy_wrap_all_images_in_links))
          lp.__send__(:html=, lp.__send__(:legacy_enforce_gif_like_videos))
          lp.__send__(:html=, lp.__send__(:legacy_add_control_class_to_codeblock))
          lp.__send__(:html=, lp.__send__(:legacy_add_control_panel_to_codeblock))
          lp.__send__(:html=, lp.__send__(:legacy_add_fullscreen_button_to_panel, action_html))
          lp.__send__(:html=, lp.__send__(:legacy_wrap_all_tables))
          lp.__send__(:html=, lp.__send__(:legacy_remove_empty_paragraphs))
          lp.__send__(:html=, lp.__send__(:legacy_escape_colon_emojis_in_codeblock))
          lp.__send__(:html=, lp.__send__(:legacy_unescape_raw_tag_in_codeblocks)) if lp.html.present?
          lp.__send__(:html=, lp.__send__(:legacy_wrap_mentions_with_links)) if lp.html.present?

          native_out = described_class.postprocess_rendered_html(
            fragment,
            app_domain: app_domain,
            fullscreen_action_html: action_html,
            existing_usernames: existing_users,
            base_url: base_url,
            run_target_blank: true,
            normalize_document: true,
          )

          # When all paragraphs were empty, Rust intentionally returns nil to defer to Nokogiri.
          if native_out.nil?
            expect(Html::Parser.new(fragment).remove_empty_paragraphs.html.strip).to eq("")
          else
            expect(native_out).to eq(lp.html), "postprocess_rendered_html iter #{iteration}"
          end
        end
      end
    end
  end

  describe ".calendar_grid_days_html (CalendarHelper#calendar_grid_days_html)" do
    let(:calendar_view) do
      controller = CalendarController.new
      controller.request = ActionDispatch::TestRequest.create
      controller.view_context
    end

    let(:grid_for) do
      ->(display_month) { [display_month.beginning_of_week(:sunday), display_month.end_of_month.end_of_week(:sunday)] }
    end

    let(:native_for) do
      lambda do |grid_start, grid_end, options|
        selected_range = options[:selected_range]
        described_class.calendar_grid_days_html(
          grid_start.jd, grid_end.jd, options[:display_month].month, options[:event_days].map(&:jd),
          !selected_range.nil?, selected_range&.begin&.jd || 0, selected_range&.end&.jd || 0,
          options[:today].jd, calendar_view.calendar_path, options[:type_of]
        )
      end
    end

    let(:assert_grid_parity) do
      lambda do |grid_start, grid_end, options, message = nil|
        legacy = calendar_view.__send__(:legacy_calendar_grid_days_html, grid_start, grid_end, **options)
        actual = calendar_view.calendar_grid_days_html(grid_start, grid_end, **options)
        expect(actual).to eq(legacy), message
        expect(actual).to be_html_safe
        actual
      end
    end

    let(:options_for) do
      lambda do |display_month, event_days: [], selected_range: nil, today: display_month, type_of: nil|
        { display_month: display_month, event_days: event_days.to_set, selected_range: selected_range,
          today: today, type_of: type_of }
      end
    end

    it "matches link_to and calendar_path for a selected, filtered month with events" do
      display_month = Date.new(2026, 3, 1)
      grid_start, grid_end = grid_for.call(display_month)
      options = options_for.call(
        display_month,
        event_days: [Date.new(2026, 3, 11), Date.new(2026, 4, 2), Date.new(2026, 5, 1)],
        selected_range: Date.new(2026, 3, 10)..Date.new(2026, 3, 12),
        today: Date.new(2026, 3, 11),
        type_of: "live_stream",
      )

      expect(native_for.call(grid_start, grid_end, options)).to be_present
      html = assert_grid_parity.call(grid_start, grid_end, options)
      expect(html.lines.size).to eq(35)
      expect(html).to include(
        '<a class="calendar__day text-center p-1 calendar__day--has-event calendar__day--selected ' \
        'calendar__day--today" data-calendar-day="2026-03-11" ' \
        'href="/calendar?end=2026-03-11&amp;start=2026-03-11&amp;type_of=live_stream">11</a>',
      )
    end

    it "matches across year boundaries, leap days, and unselected ranges" do
      [Date.new(2026, 12, 1), Date.new(2027, 1, 1), Date.new(2028, 2, 1), Date.new(1583, 1, 1),
       Date.new(9999, 11, 1)].each do |display_month|
        grid_start, grid_end = grid_for.call(display_month)
        options = options_for.call(display_month, event_days: [grid_start, grid_end], today: grid_end)
        expect(native_for.call(grid_start, grid_end, options)).to be_present
        assert_grid_parity.call(grid_start, grid_end, options, display_month.iso8601)
      end
    end

    it "returns nil outside the fast path so the helper falls back to the legacy render" do
      display_month = Date.new(2026, 10, 1)
      grid_start, grid_end = grid_for.call(display_month)
      ["a b", "x&y", "<b>", "café", "a.b", ["takeover"]].each do |type_of|
        options = options_for.call(display_month, type_of: type_of)
        expect(native_for.call(grid_start, grid_end, options)).to be_nil, type_of.inspect
        assert_grid_parity.call(grid_start, grid_end, options, type_of.inspect)
      end

      [Date.new(1582, 10, 1), Date.new(9999, 12, 1)].each do |edge_month|
        options = options_for.call(edge_month)
        expect(native_for.call(*grid_for.call(edge_month), options)).to be_nil
        assert_grid_parity.call(*grid_for.call(edge_month), options)
      end

      options = options_for.call(display_month)
      expect(native_for.call(grid_start, grid_start + 62, options)).to be_nil
      assert_grid_parity.call(grid_start, grid_start + 62, options)

      [
        [2**64, 2**64, 10, [], false, 0, 0, 0, "/calendar", nil],
        [2_461_315, 2_461_315, 10, [2**64], false, 0, 0, 0, "/calendar", nil],
        [2_461_315, 2_461_315, 10, ["x"], false, 0, 0, 0, "/calendar", nil],
        [2_461_315, 2_461_315, 10, [], false, 0, 0, 0, "/calendar?x=1", nil],
        [2_461_315.0, 2_461_315, 10, [], false, 0, 0, 0, "/calendar", nil],
        [2_461_315, 2_461_315, 10, [], false, 0, 0, 0, "/calendar", :takeover],
      ].each do |args|
        expect(described_class.calendar_grid_days_html(*args)).to be_nil, args.inspect
      end
    end

    it "matches the legacy render across 1,000 randomized grids" do
      rng = Random.new(424_242)
      type_ofs = [nil, "takeover", "live_stream", "Q-1_z", "a b", "x&y", "<b>", ["takeover"], "café"]
      native_hits = 0

      1_000.times do |iteration|
        display_month = Date.new(rng.rand(1990..2100), rng.rand(1..12), 1)
        grid_start, grid_end = grid_for.call(display_month)
        # Occasionally widen or narrow the grid past what the widget renders.
        grid_end += rng.rand(-40..40) if rng.rand < 0.1
        range_start = grid_start + rng.rand(-10..45)
        options = options_for.call(
          display_month,
          event_days: Array.new(rng.rand(0..12)) { grid_start + rng.rand(-5..48) },
          selected_range: (range_start..(range_start + rng.rand(-3..20)) if rng.rand < 0.6),
          today: [grid_start + rng.rand(0..41), Date.new(2026, 10, 28)].sample(random: rng),
          type_of: type_ofs.sample(random: rng),
        )

        native_hits += 1 if native_for.call(grid_start, grid_end, options)
        assert_grid_parity.call(grid_start, grid_end, options, "iter #{iteration}")
      end

      expect(native_hits).to be > 400
    end
  end

  describe ".encode_json and .json_quote (ApplicationHelper#structured_data_json)" do
    let(:helper) { ApplicationController.helpers }
    let(:line_separator) { 0x2028.chr(Encoding::UTF_8) }
    let(:paragraph_separator) { 0x2029.chr(Encoding::UTF_8) }
    let(:tricky_strings) do
      [
        "", "plain", "<p>Tom & Jerry</p>", %("quoted" \\ back\\slash /path), "a\r\nb\tc\fd\be",
        (0..0x1f).map(&:chr).join, 0x7f.chr, "#{line_separator}js#{paragraph_separator}",
        "#{0x2027.chr(Encoding::UTF_8)}#{0x202a.chr(Encoding::UTF_8)}", "café — “quotes” 😀 漢字",
        "&amp;&lt;script&gt;", "</script><script>alert(1)</script>"
      ]
    end

    let(:assert_json_parity) do
      lambda do |value, message = nil|
        expected = value.to_json
        native = described_class.encode_json(value)
        expect(native).to eq(expected), message if native
        expect(helper.structured_data_json(value)).to eq(expected), message
        native
      end
    end

    it "matches ActiveSupport's to_json for article JSON-LD documents" do
      comment = lambda do |id|
        { "@type": "Comment", "@id": "#comment-#{id}", text: "<p>Reply #{id} &amp; more</p>\n",
          author: { "@type": "Person", name: "User #{id}", url: "https://dev.to/user#{id}" },
          datePublished: "2026-10-29T10:00:00Z", url: "https://dev.to/user/comment/#{id}",
          interactionStatistic: [{ "@type": "InteractionCounter", userInteractionCount: id }] }
      end
      json_ld = {
        "@context": "http://schema.org", "@type": "Article", headline: "Rust <3 Ruby & Rails",
        image: ["https://dev.to/a.png", "https://dev.to/b.png"],
        mainEntity: { "@type": "DiscussionForumPosting", text: tricky_strings.join("<br>\n") * 20,
                      comment: [comment.call(1).merge(comment: [comment.call(2)]), comment.call(3)] }
      }

      expect(assert_json_parity.call(json_ld)).to be_present
      expect(helper.structured_data_json(json_ld)).not_to include("<", ">", "&", line_separator)
    end

    it "matches to_json for scalars, empty containers, and duplicate stringified keys" do
      [nil, true, false, 0, -1, 2**62, -(2**63), (2**63) - 1, :sym, :"<sym>", [], {}, [[]], { a: {} },
       { a: 1 }.merge("a" => 2), { "" => "" }, [nil, false, [true, { x: [:y] }]], *tricky_strings,
       tricky_strings.to_h { |s| [s, s] }, tricky_strings.to_h { |s| [s.to_sym, s.to_sym] }].each do |value|
        expect(assert_json_parity.call(value)).not_to be_nil, value.inspect
      end

      tricky_strings.each do |string|
        expect(described_class.json_quote(string)).to eq(string.to_json)
        expect(described_class.json_quote(string, escape_html_entities: false))
          .to eq(ActiveSupport::JSON.encode(string, escape_html_entities: false))
      end
    end

    it "matches to_json when HTML entity escaping is turned off" do
      value = { "html" => tricky_strings }.merge(html: tricky_strings.join)
      original = ActiveSupport::JSON::Encoding.escape_html_entities_in_json
      ActiveSupport::JSON::Encoding.escape_html_entities_in_json = false
      expect(helper.structured_data_json(value)).to eq(value.to_json)
      expect(described_class.encode_json(value, escape_html_entities: false)).to eq(value.to_json)
      expect(value.to_json).to include("<p>Tom & Jerry</p>")
    ensure
      ActiveSupport::JSON::Encoding.escape_html_entities_in_json = original
    end

    it "returns nil outside the fast path so the helper falls back to to_json" do
      deep_array = 100.times.reduce([]) { |acc, _elem| [acc] } # 101 levels
      [1.5, Float::NAN, 2**64, -(2**63) - 1, Time.zone.at(0), Date.new(2026, 1, 1), Object.new,
       "safe <b>".html_safe, ActiveSupport::HashWithIndifferentAccess.new(a: 1), Class.new(Array).new([1]),
       (+"caf\xC3").force_encoding("UTF-8"), (+"caf\xE9").force_encoding("ISO-8859-1"), "abc".b,
       { 1 => "integer key" }, { nil => "nil key" }, { "x" => [1, 2.5] }, deep_array].each do |value|
        expect(described_class.encode_json(value)).to be_nil, value.inspect
        begin
          expected = value.to_json
        rescue JSON::GeneratorError => e
          expect { helper.structured_data_json(value) }.to raise_error(e.class)
          next
        end
        expect(helper.structured_data_json(value)).to eq(expected), value.inspect
      end

      expect(assert_json_parity.call(99.times.reduce([]) { |acc, _elem| [acc] })).not_to be_nil
      expect(described_class.json_quote("safe".html_safe)).to be_nil
      expect(described_class.json_quote(:sym)).to be_nil
      expect(described_class.json_quote((+"caf\xE9").force_encoding("ISO-8859-1"))).to be_nil
    end

    it "falls back to to_json when a different JSON encoder is configured" do
      encoder = Class.new(ActiveSupport::JSON::Encoding::JSONGemEncoder)
      allow(ActiveSupport::JSON::Encoding).to receive(:json_encoder).and_return(encoder)
      allow(described_class).to receive(:encode_json).and_call_original

      expect(helper.structured_data_json({ a: "<b>" })).to eq({ a: "<b>" }.to_json)
      expect(described_class).not_to have_received(:encode_json)
    end

    it "matches to_json across 1,000 randomized documents" do
      rng = Random.new(424_242)
      alphabet = ["a", "Z", "0", " ", "<", ">", "&", '"', "\\", "/", "\n", "\r", "\t", 0.chr,
                  0x1f.chr, 0x7f.chr, "é", "😀", "漢", line_separator, paragraph_separator,
                  0x2027.chr(Encoding::UTF_8), "—", "'", "{", "}", ":", ","]
      random_string = -> { Array.new(rng.rand(0..24)) { alphabet.sample(random: rng) }.join }
      out_of_domain = [1.25, Time.zone.at(0), "x".html_safe, 2**70, (+"caf\xE9").force_encoding("ISO-8859-1")]
      random_value = lambda do |depth|
        case rng.rand(depth > 3 ? 6 : 9)
        when 0 then random_string.call
        when 1 then random_string.call.to_sym
        when 2 then rng.rand(-(2**63)..((2**63) - 1)) / (10**rng.rand(0..18))
        when 3 then [nil, true, false].sample(random: rng)
        when 4 then rng.rand < 0.01 ? out_of_domain.sample(random: rng) : random_string.call
        when 5 then random_string.call
        when 6, 7
          Array.new(rng.rand(0..4)).to_h do
            key = rng.rand < 0.5 ? random_string.call : random_string.call.to_sym
            [key, random_value.call(depth + 1)]
          end
        else Array.new(rng.rand(0..4)) { random_value.call(depth + 1) }
        end
      end
      native_hits = 0

      1_000.times do |iteration|
        value = random_value.call(0)
        native_hits += 1 if assert_json_parity.call(value, "iter #{iteration}: #{value.inspect}")
      end

      expect(native_hits).to be > 900
    end
  end

  describe "feed import pipeline native helpers" do
    describe ".truncate_feed_xml_items" do
      it "truncates RSS <item> and Atom <entry> feeds to max_items while preserving XML structure" do
        rss = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <rss version="2.0">
            <channel>
              <title>Test Blog</title>
              <item><title>Post 1</title><link>https://example.com/1</link></item>
              <item><title>Post 2</title><link>https://example.com/2</link></item>
              <item><title>Post 3</title><link>https://example.com/3</link></item>
            </channel>
          </rss>
        XML

        truncated = described_class.truncate_feed_xml_items(rss, 2)
        parsed = Feedjira.parse(truncated)
        expect(parsed.entries.map(&:title)).to eq(["Post 1", "Post 2"])

        # Returns identical String object when item count <= max_items
        expect(described_class.truncate_feed_xml_items(rss, 5)).to equal(rss)
      end

      it "ignores </entry> inside CDATA sections and comments" do
        atom = <<~XML
          <feed xmlns="http://www.w3.org/2005/Atom">
            <!-- <entry><title>Commented out</title></entry> -->
            <entry>
              <title>First</title>
              <content type="html"><![CDATA[<p>Literal </entry> inside CDATA</p>]]></content>
            </entry>
            <entry>
              <title>Second</title>
            </entry>
          </feed>
        XML

        truncated = described_class.truncate_feed_xml_items(atom, 1)
        expect(truncated).to include("First")
        expect(truncated).to include("Literal </entry> inside CDATA")
        expect(truncated).not_to include("Second")
      end

      it "matches legacy post-parse truncation across 1,000 randomized RSS and Atom feeds" do
        rng = Random.new(20_261_029)

        1_000.times do |i|
          is_atom = rng.rand < 0.5
          item_count = rng.rand(0..12)
          max_items = rng.rand(1..8)
          tag = is_atom ? "entry" : "item"

          items = Array.new(item_count) do |idx|
            cdata = rng.rand < 0.3 ? "<![CDATA[<p>Body #{idx} with </#{tag}> inside</p>]]>" : "Body #{idx}"
            comment = rng.rand < 0.2 ? "<!-- <#{tag}><title>Fake</title></#{tag}> -->" : ""
            "#{comment}<#{tag}><title>Item #{i}-#{idx}</title><description>#{cdata}</description></#{tag}>"
          end.join("\n")

          xml = if is_atom
                  "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>F</title>#{items}</feed>"
                else
                  "<rss version=\"2.0\"><channel><title>F</title>#{items}</channel></rss>"
                end

          truncated = described_class.truncate_feed_xml_items(xml, max_items)
          expected_titles = Array.new([item_count, max_items].min) { |idx| "Item #{i}-#{idx}" }
          actual_titles = xml.scan(%r{<title>Item [^<]+</title>}).first(max_items)
          truncated_titles = truncated.scan(%r{<title>Item [^<]+</title>})
          expect(truncated_titles).to eq(actual_titles)
          expect(truncated_titles.size).to eq(expected_titles.size)
          expect(truncated).to end_with(is_atom ? "</feed>" : "</channel></rss>")
        end
      end
    end

    describe ".feed_html_content" do
      let(:legacy_html_content) do
        lambda do |content|
          return false if content.blank?

          block_tag_count = content.scan(/<\s*(p|div|h[1-6]|ul|ol|li|blockquote|pre|table|section|figure)[\s>]/i).size
          return false if block_tag_count.zero?

          paragraph_breaks = content.scan(/\n\s*\n/).size
          block_tag_count > paragraph_breaks
        end
      end

      it "matches the legacy HTML vs Markdown heuristic across samples and 1,000 randomized inputs" do
        samples = [
          "",
          "Plain text content",
          "<p>Paragraph 1</p><p>Paragraph 2</p>",
          "### Heading\n\nParagraph 1\n\nParagraph 2",
          "### Heading\n\nText\n\n<p style=\"text-align: center\">link</p>\n\nMore text",
          "<div><h1>Title</h1>\n\n<p>Body</p></div>",
        ]

        samples.each do |sample|
          expect(described_class.feed_html_content(sample)).to eq(legacy_html_content.call(sample)), sample.inspect
        end

        rng = Random.new(20_261_030)
        tokens = [
          "<p>text</p>", "<DIV class='x'>", "<h3>Title</h3>", "<ul><li>item</li></ul>",
          "<blockquote>quote</blockquote>", "<pre>code</pre>", "<table><tr><td>1</td></tr></table>",
          "<section>s</section>", "<figure>f</figure>", "<span>inline</span>", "<panything>",
          "\n\n", "\n  \n", "### Markdown heading\n", "plain words "
        ]
        1_000.times do
          str = Array.new(rng.rand(0..15)) { tokens.sample(random: rng) }.join
          expect(described_class.feed_html_content(str)).to eq(legacy_html_content.call(str)), str.inspect
        end
      end
    end

    describe ".postprocess_feed_markdown" do
      let(:legacy_postprocess_feed_markdown) do
        lambda do |content|
          content
            .gsub("```\n\n```", "")
            .gsub(/&nbsp;|\u00A0/, " ")
            .gsub(/\{%\syoutube\s(.{11,18})\s%\}/) { |match| match.gsub("\\_", "_") }
        end
      end

      it "strips empty code fences, normalizes nbsp entities/chars, and matches legacy across 1,000 random inputs" do
        raw = "Intro\n```\n\n```\nHello&nbsp;world\u00A0there\n{% youtube dQw4w9WgXcQ\\_123 %}\nOutro"
        expect(described_class.postprocess_feed_markdown(raw))
          .to eq("Intro\n\nHello world there\n{% youtube dQw4w9WgXcQ_123 %}\nOutro")

        rng = Random.new(20_261_031)
        fragments = [
          "```\n\n```", "```ruby\nputs 1\n```", "&nbsp;", "\u00A0", " normal text ",
          "{% youtube dQw4w9WgXcQ\\_test %}", "{% youtube abcdefghijk\\_%}",
          "{% youtube too_short\\_x %}", "{% youtube #{'a' * 30}\\_long %}", "\n"
        ]
        1_000.times do
          sample = Array.new(rng.rand(1..12)) { fragments.sample(random: rng) }.join
          expect(described_class.postprocess_feed_markdown(sample))
            .to eq(legacy_postprocess_feed_markdown.call(sample)), sample.inspect
        end
      end
    end

    describe ".resolve_feed_markdown_images" do
      let(:legacy_resolve_feed_markdown_images) do
        lambda do |content, base_url, source_url|
          source_dir = source_url.sub(%r{/[^/]*\z}, "")
          resolve = lambda do |src|
            src.start_with?("/") ? "#{base_url}#{src}" : "#{source_dir}/#{src}"
          end
          step1 = content.gsub(%r{(<img\s[^>]*?src=["'])(?!https?://)([^"']+)(["'])}) do
            "#{Regexp.last_match(1)}#{resolve.call(Regexp.last_match(2))}#{Regexp.last_match(3)}"
          end
          step1.gsub(%r{(!\[[^\]]*\]\()(?!https?://)([^)]+)(\))}) do
            "#{Regexp.last_match(1)}#{resolve.call(Regexp.last_match(2))}#{Regexp.last_match(3)}"
          end
        end
      end

      it "resolves root-relative and path-relative URLs and matches legacy across 1,000 random inputs" do
        base = "https://blog.example.com"
        source = "https://blog.example.com/2026/10/post-slug"
        content = "![a](/img/one.png) ![b](two.jpg) <img src=\"/img/three.gif\"> " \
                  "<img src=\"\" data-src=\"/img/lazy.png\"> ![c](https://cdn.example.com/four.png)"

        resolved = described_class.resolve_feed_markdown_images(content, base, source)
        expect(resolved).to eq(legacy_resolve_feed_markdown_images.call(content, base, source))

        rng = Random.new(20_261_101)
        pieces = [
          "![alt](/root/img.png)", "![alt](rel/img.jpg)", "![](https://cdn.example.com/a.png)",
          "<img src=\"/a/b.png\">", "<img alt='x' src='rel.gif'>", "<img src=\"https://example.com/x.png\">",
          "<img src=\"\" data-src=\"/lazy.png\">", "<img src=\"https://example.com/1.png\" data-src=\"/2.png\">",
          "plain text ![unclosed(abc) <img not-an-src>", " "
        ]
        1_000.times do
          sample = Array.new(rng.rand(1..10)) { pieces.sample(random: rng) }.join(" ")
          expect(described_class.resolve_feed_markdown_images(sample, base, source))
            .to eq(legacy_resolve_feed_markdown_images.call(sample, base, source)), sample.inspect
        end
      end
    end

    describe ".format_feed_tags, .extract_feed_author, and .sanitize_feed_error" do
      let(:legacy_format_tags) do
        lambda do |categories|
          Array(categories).first(4).map { |t| t.to_s.gsub(/[^[:alnum:]]/, "").slice(0, 20) }.join(",")
        end
      end

      let(:legacy_extract_author) do
        lambda do |str|
          email = str[/[\w.+-]+@[\w.-]+\.\w+/]
          name = str.sub(/<[^>]+>/, "").strip
          [email, name]
        end
      end

      let(:legacy_sanitize_error) do
        lambda do |message|
          message.to_s.gsub(%r{/[\w/.-]+\.rb:\d+}, "[path]").truncate(500)
        end
      end

      it "formats up to 4 ASCII tags and matches legacy across 1,000 randomized tag arrays" do
        expect(described_class.format_feed_tags(["Ruby on Rails!", "web-dev", "a" * 25, "t4", "t5"]))
          .to eq("RubyonRails,webdev,#{'a' * 20},t4")
        expect(described_class.format_feed_tags(["café"])).to be_nil

        rng = Random.new(20_261_102)
        tag_pool = ["ruby", "Ruby on Rails!", "web-dev_2026", "a" * 25, "c++", "100% pure", "", "café"]
        1_000.times do
          tags = Array.new(rng.rand(0..6)) { tag_pool.sample(random: rng) }
          res = described_class.format_feed_tags(tags)
          if tags.first(4).all?(&:ascii_only?)
            expect(res).to eq(legacy_format_tags.call(tags)), tags.inspect
          else
            expect(res).to be_nil
          end
        end
      end

      it "extracts email and stripped name from author strings across 1,000 randomized inputs" do
        expect(described_class.extract_feed_author("Alice Smith <alice+rss@example.com>"))
          .to eq(["alice+rss@example.com", "Alice Smith"])
        expect(described_class.extract_feed_author("Alice (alice@example.com.)"))
          .to eq(["alice@example.com", "Alice (alice@example.com.)"])
        expect(described_class.extract_feed_author("Alice (alice@example.com-x)"))
          .to eq(["alice@example.com", "Alice (alice@example.com-x)"])
        expect(described_class.extract_feed_author("Bob Jones"))
          .to eq([nil, "Bob Jones"])

        rng = Random.new(20_261_103)
        names = ["Alice Smith", "Bob-Jones", "\"Carol D.\"", "  Dave  ", ""]
        emails = [
          "alice@example.com", "bob+tag@example.org", "carol_1@forem.local",
          "dave@example.com.", "erin@example.org-x", "not-an-email"
        ]
        formats = [
          ->(n, e) { "#{n} <#{e}>" },
          ->(n, e) { "#{n} (#{e})" },
          ->(n, e) { "#{e} (#{n})" },
          ->(n, _e) { n },
          ->(_n, e) { e },
        ]
        1_000.times do
          sample = formats.sample(random: rng).call(names.sample(random: rng), emails.sample(random: rng))
          expect(described_class.extract_feed_author(sample))
            .to eq(legacy_extract_author.call(sample)), sample.inspect
        end
      end

      it "sanitizes Ruby file paths and truncates long error messages across 1,000 randomized inputs" do
        msg = "Failed at /Users/dev/app/services/feeds/import.rb:123:in `call'"
        expect(described_class.sanitize_feed_error(msg)).to eq("Failed at [path]:in `call'")
        expect(described_class.sanitize_feed_error("a" * 600).length).to eq(500)

        rng = Random.new(20_261_104)
        chunks = [
          "Error in /Users/dev/forem/app/services/feeds/import.rb:42:in `block'",
          "at /app/lib/markdown.rb:100",
          "from /bundle/gems/ nokogiri-1.16/lib/nokogiri.rb:9",
          "from /bundle/gems/feedjira-3.2/lib/feedjira.rb:15",
          "https://example.com/app/test.rb",
          "Some generic exception message with details " * 5,
        ]
        1_000.times do
          sample = Array.new(rng.rand(1..15)) { chunks.sample(random: rng) }.join(" - ")
          expect(described_class.sanitize_feed_error(sample))
            .to eq(legacy_sanitize_error.call(sample)), sample.inspect
        end
      end
    end
  end

  describe "ApplicationMetalController & BillboardEvent Kernels (forem_core::metal)" do
    describe ".verify_authenticity_token" do
      let(:csrf_harness) do
        Class.new(ApplicationMetalController) do
          attr_accessor :mock_path, :mock_method, :mock_real_token

          def request
            @request ||= Struct.new(:env, :path, :request_method).new(
              { ActionController::RequestForgeryProtection::CSRF_TOKEN => mock_real_token },
              mock_path || "/bb_tabulations",
              mock_method || "POST",
            )
          end

          def generate_global_masked(real_raw)
            global = OpenSSL::HMAC.digest(OpenSSL::Digest.new("SHA256"), real_raw, "!real_csrf_token")
            mask_token(global)
          end

          def generate_real_masked(real_raw)
            mask_token(real_raw)
          end

          def generate_per_form_masked(real_raw, path, method)
            per_form = OpenSSL::HMAC.digest(
              OpenSSL::Digest.new("SHA256"), real_raw, "#{path.chomp('/')}##{method.downcase}"
            )
            mask_token(per_form)
          end
        end.new
      end

      it "verifies global, real, unmasked, and per-form CSRF tokens and matches Rails across 1,000 random inputs" do
        real_raw = SecureRandom.random_bytes(32)
        encoded_real = Base64.urlsafe_encode64(real_raw, padding: false)
        csrf_harness.mock_real_token = encoded_real

        global_masked = csrf_harness.generate_global_masked(real_raw)
        real_masked = csrf_harness.generate_real_masked(real_raw)
        per_form_masked = csrf_harness.generate_per_form_masked(real_raw, "/bb_tabulations/", "PATCH")

        expect(
          [
            described_class.verify_authenticity_token(global_masked, encoded_real),
            described_class.verify_authenticity_token(real_masked, encoded_real),
            described_class.verify_authenticity_token(encoded_real, encoded_real),
            described_class.verify_authenticity_token(per_form_masked, encoded_real, "/bb_tabulations/", "PATCH"),
            described_class.verify_authenticity_token(per_form_masked, encoded_real, "/bb_tabulations", "POST"),
            described_class.verify_authenticity_token("", encoded_real),
            described_class.verify_authenticity_token("invalid!base64", encoded_real),
            described_class.verify_authenticity_token(global_masked, "short"),
          ],
        ).to eq([true, true, true, true, false, false, false, nil])

        rng = Random.new(20_261_103)
        paths = ["/bb_tabulations", "/bb_tabulations/", "/page_views", "/feed_events/"]
        methods = %w[POST PUT PATCH DELETE]

        1_000.times do |i|
          raw_key = rng.bytes(32)
          enc_key = Base64.urlsafe_encode64(raw_key, padding: rng.rand < 0.3)
          path = paths.sample(random: rng)
          method = methods.sample(random: rng)
          per_form_enabled = rng.rand < 0.5

          csrf_harness.mock_real_token = enc_key
          csrf_harness.mock_path = path
          csrf_harness.mock_method = method
          csrf_harness.request.path = path
          csrf_harness.request.request_method = method
          csrf_harness.request.env[ActionController::RequestForgeryProtection::CSRF_TOKEN] = enc_key
          allow(csrf_harness).to receive(:per_form_csrf_tokens).and_return(per_form_enabled)

          candidate = case i % 7
                      when 0 then csrf_harness.generate_global_masked(raw_key)
                      when 1 then csrf_harness.generate_real_masked(raw_key)
                      when 2 then enc_key
                      when 3 then csrf_harness.generate_per_form_masked(raw_key, path, method)
                      when 4 then csrf_harness.generate_per_form_masked(raw_key, "/other", method)
                      when 5 then Base64.urlsafe_encode64(rng.bytes(rng.rand(1..80)), padding: rng.rand < 0.5)
                      else "bad-token-#{i}-!@#"
                      end

          native_res = if per_form_enabled
                         described_class.verify_authenticity_token(candidate, enc_key, path, method)
                       else
                         described_class.verify_authenticity_token(candidate, enc_key)
                       end
          rails_res = ActionController::RequestForgeryProtection.instance_method(:valid_authenticity_token?)
            .bind_call(csrf_harness, {}, candidate)

          expect(native_res).to eq(rails_res), "iteration #{i}: candidate=#{candidate.inspect}"
          expect(csrf_harness.valid_authenticity_token?({}, candidate)).to eq(rails_res)
        end
      end
    end

    describe ".verify_hs256_jwt" do
      let(:secret) { Rails.application.secret_key_base }
      let(:metal_controller) { ApplicationMetalController.new }

      it "verifies HS256 JWT tokens, rejects invalid/expired tokens, and matches JWT.decode across 1,000 inputs" do
        now_sec = Time.now.to_i
        valid_token = JWT.encode({ "user_id" => 42, "exp" => now_sec + 300 }, secret, "HS256")
        expired_token = JWT.encode({ "user_id" => 42, "exp" => now_sec - 10 }, secret, "HS256")
        wrong_secret_token = JWT.encode({ "user_id" => 42 }, "wrong_secret", "HS256")

        expect(described_class.verify_hs256_jwt(valid_token, secret, now_sec))
          .to eq({ "user_id" => 42, "exp" => now_sec + 300 })
        expect(described_class.verify_hs256_jwt(expired_token, secret, now_sec)).to be(false)
        expect(described_class.verify_hs256_jwt(wrong_secret_token, secret, now_sec)).to be(false)
        expect(described_class.verify_hs256_jwt("invalid.token", secret, now_sec)).to be(false)

        # Uncommon registered claim (`nbf`) defers to Ruby `JWT.decode`
        nbf_token = JWT.encode({ "user_id" => 42, "nbf" => now_sec - 10 }, secret, "HS256")
        expect(described_class.verify_hs256_jwt(nbf_token, secret, now_sec)).to be_nil
        expect(metal_controller.decode_auth_token(nbf_token)).to eq({ "user_id" => 42, "nbf" => now_sec - 10 })

        rng = Random.new(20_261_104)
        1_000.times do |i|
          token = case i % 5
                  when 0
                    JWT.encode({ "user_id" => rng.rand(1..1_000_000) }, secret, "HS256")
                  when 1
                    JWT.encode(
                      { "user_id" => rng.rand(1..1_000_000), "exp" => now_sec + rng.rand(10..3600) },
                      secret,
                      "HS256",
                    )
                  when 2
                    JWT.encode(
                      { "user_id" => rng.rand(1..1_000_000), "exp" => now_sec - rng.rand(1..3600) },
                      secret,
                      "HS256",
                    )
                  when 3
                    JWT.encode({ "user_id" => rng.rand(1..1_000_000) }, "bad_secret_#{i}", "HS256")
                  else
                    "malformed.#{i}.token"
                  end

          expected = metal_controller.__send__(:legacy_decode_auth_token, token)
          actual = metal_controller.decode_auth_token(token)
          expect(actual).to eq(expected), "iteration #{i}: token=#{token}"
        end
      end
    end

    describe ".billboard_event_update_sql and .billboard_event_insert_sql" do
      it "matches legacy_add_impression_seconds_sql across 1,000 randomized inputs" do
        rng = Random.new(20_261_105)
        id_samples = [1, 42, "99", "  123  ", "42px", "px42", "-5", "1_000", "1__000", "", "   ", nil, [1], { a: 1 }]
        user_samples = [nil, 1, 777, "888", ""]

        1_000.times do |i|
          id = id_samples.sample(random: rng)
          uid = user_samples.sample(random: rng)
          secs = rng.rand(1..60)
          now = Time.at(1_700_000_000 + rng.rand(0..100_000_000), rng.rand < 0.2 ? 0 : rng.rand(1..999_999)).utc
          throttle = rng.rand(1..30).seconds

          expected = BillboardEvent.__send__(
            :legacy_add_impression_seconds_sql,
            id: id, user_id: uid, now: now, seconds: secs, throttle: throttle,
          )
          actual = BillboardEvent.build_add_impression_seconds_sql(
            id: id, user_id: uid, now: now, seconds: secs, throttle: throttle,
          )
          expect(actual).to eq(expected), "iteration #{i}: id=#{id.inspect} uid=#{uid.inspect}"
        end
      end

      it "matches legacy_create_with_async_commit_sql across 1,000 randomized inputs and supports inline EXISTS" do
        billboard = Billboard.new(id: 555)
        now = Time.utc(2026, 11, 3, 17, 30, 0, 123_456)

        # Inline WHERE EXISTS when billboard_id is passed without a Billboard model instance
        inline_sql = BillboardEvent.build_create_with_async_commit_sql(
          {
            billboard_id: "555",
            category: "impression",
            context_type: "home",
            user_id: 77,
            article_id: "42",
            geolocation: "US-NY",
            user_agent: "Mozilla/5.0's test"
          },
          now: now,
        )
        expect(inline_sql).to include("SELECT 42, 'impression', 'home', 1")
        expect(inline_sql).to end_with(
          'WHERE EXISTS (SELECT 1 FROM "display_ads" WHERE "display_ads"."id" = 555) RETURNING "id"',
        )

        rng = Random.new(20_261_106)
        categories = %w[impression click signup conversion invalid_cat] + [nil]
        contexts = %w[home article email embed invalid_ctx] + [nil]
        geos = [nil, "US-NY", "CA-ON", "O'Brien"]
        uas = [nil, "Mozilla/5.0 (Macintosh)", "Custom'Agent\\1.0", ""]
        article_ids = [nil, 42, "100", "", [1]]

        1_000.times do |i|
          cat = categories.sample(random: rng)
          ctx = contexts.sample(random: rng)
          # Use anonymous user for signup/conversion so legacy validation doesn't need DB queries
          uid = %w[signup conversion].include?(cat) ? nil : [nil, 12, "34"].sample(random: rng)
          attrs = {
            billboard: rng.rand < 0.15 ? nil : billboard,
            category: cat,
            context_type: ctx,
            user_id: uid,
            article_id: article_ids.sample(random: rng),
            geolocation: geos.sample(random: rng),
            user_agent: uas.sample(random: rng)
          }
          ts = Time.at(1_700_000_000 + rng.rand(0..100_000_000), rng.rand < 0.2 ? 0 : rng.rand(1..999_999)).utc

          expected = BillboardEvent.__send__(:legacy_create_with_async_commit_sql, attrs, now: ts)
          actual = BillboardEvent.build_create_with_async_commit_sql(attrs, now: ts)
          expect(actual).to eq(expected), "iteration #{i}: attrs=#{attrs.inspect}"
        end
      end
    end

    describe ".origin_in_comma_list, .valid_uuid, and .feed_events_advisory_lock_key" do
      it "matches legacy Ruby implementations across 1,000 randomized inputs" do
        rng = Random.new(20_261_107)
        origins_pool = [
          "https://embed.example.com", "https://other.example.com",
          "https://dev.to", "http://localhost:3000", ""
        ]

        1_000.times do |i|
          raw_list = Array.new(rng.rand(0..5)) { "  #{origins_pool.sample(random: rng)} \t" }.join(",")
          candidate = origins_pool.sample(random: rng)
          expected_origin = raw_list.to_s.split(",").map(&:strip).reject(&:empty?).include?(candidate)
          expect(described_class.origin_in_comma_list(candidate, raw_list)).to eq(expected_origin)

          uuid_candidate = case i % 4
                           when 0 then SecureRandom.uuid
                           when 1 then SecureRandom.uuid.upcase
                           when 2 then "#{SecureRandom.uuid}x"
                           else "not-a-uuid-#{i}"
                           end
          expect(described_class.valid_uuid(uuid_candidate))
            .to eq(Feeds::RecordConfigVisit::UUID_PATTERN.match?(uuid_candidate))
          expect(Feeds::RecordConfigVisit.valid_uuid?(uuid_candidate))
            .to eq(Feeds::RecordConfigVisit::UUID_PATTERN.match?(uuid_candidate))

          uid = rng.rand(-1_000_000..10_000_000)
          expected_lock = Digest::SHA256.digest("feed_events:#{uid}").unpack1("q>")
          expect(described_class.feed_events_advisory_lock_key(uid)).to eq(expected_lock)
        end
      end
    end

    describe ".valid_request_origin (ValidRequest#valid_request_origin?)" do
      let(:harness_class) do
        Class.new do
          include ValidRequest

          attr_accessor :mock_request

          def request
            mock_request
          end
        end
      end

      let(:mock_req_class) do
        Struct.new(:referer, :origin, :base_url, :host, :port)
      end

      it "matches legacy_valid_request_origin? across 1,000 randomized inputs and handles null_origin" do
        harness = harness_class.new
        rng = Random.new(20_261_108)
        referers = [
          nil, "", "   ",
          "https://dev.to/ben/some-post",
          "http://dev.to/ben/some-post",
          "https://dev.to:3000/feed",
          "http://localhost:3000/page",
          "https://evil.example.com/phish",
          "https://Sub.Dev.To:8080/path?q=1#frag",
          "mailto:user@example.com",
          "not a valid url [::1"
        ]
        origins = [
          nil, "null", "https://dev.to", "http://dev.to",
          "https://dev.to:3000", "http://localhost:3000",
          "https://evil.example.com", "https://sub.dev.to:8080"
        ]
        hosts = ["dev.to", "localhost", "sub.dev.to", "evil.example.com"]
        ports = [80, 443, 3000, 8080]
        base_urls = [
          "https://dev.to", "http://dev.to",
          "https://dev.to:3000", "http://localhost:3000",
          "https://sub.dev.to:8080"
        ]

        1_000.times do |i|
          ref = referers.sample(random: rng)
          orig = origins.sample(random: rng)
          host = hosts.sample(random: rng)
          port = ports.sample(random: rng)
          base = base_urls.sample(random: rng)

          harness.mock_request = mock_req_class.new(
            ref,
            orig,
            base,
            host,
            port,
          )

          if ref.blank? && orig == "null"
            expect { harness.__send__(:evaluate_request_origin) }
              .to raise_error(ActionController::InvalidAuthenticityToken)
            expect { harness.__send__(:legacy_valid_request_origin?) }
              .to raise_error(ActionController::InvalidAuthenticityToken)
          else
            expected = harness.__send__(:legacy_valid_request_origin?)
            actual = harness.__send__(:evaluate_request_origin)
            expect(actual).to eq(expected),
                              "iteration #{i}: ref=#{ref.inspect} orig=#{orig.inspect} " \
                              "base=#{base.inspect} host=#{host.inspect} port=#{port.inspect}"
          end
        end
      end
    end

    describe ".extract_referrer_domain_and_path (PageView#extract_domain_and_path)" do
      it "matches legacy_extract_domain_and_path across 1,000 randomized referrer URLs" do
        rng = Random.new(20_261_109)
        referrers = [
          "https://www.google.com/search?q=ruby+rust",
          "https://news.ycombinator.com/item?id=12345",
          "https://dev.to/ben/hello-world#comments",
          "https://sub.blog.co.uk/posts/2026/11/03?utm_source=dev",
          "https://someone.github.io/post",
          "https://myblog.blogspot.com/entry",
          "https://myapp.vercel.app/page",
          "http://localhost:3000/internal",
          "https://192.168.1.1/admin",
          "https://github.com",
          "https://github.com/",
          "https://t.co/abc123XYZ",
          "android-app://com.google.android.googlequicksearchbox/",
          "https://example.invalidtld/some/path",
        ]

        expect(described_class.extract_referrer_domain_and_path("https://someone.github.io/post"))
          .to eq(["github.io", "/post"])

        1_000.times do |i|
          ref = if i % 5 == 0
                  "https://sub#{i % 20}.example.com/path/#{i}?ref=1"
                else
                  referrers.sample(random: rng)
                end

          pv_legacy = PageView.new(referrer: ref)
          pv_legacy.__send__(:legacy_extract_domain_and_path)

          pv_native = PageView.new(referrer: ref)
          pv_native.__send__(:extract_domain_and_path)

          expect([pv_native.domain, pv_native.path])
            .to eq([pv_legacy.domain, pv_legacy.path]), "iteration #{i}: ref=#{ref.inspect}"
        end
      end
    end

    describe ".match_metal_telemetry_route and .billboard_event_create_from_json_sql" do
      it "classifies metal telemetry routes and rejects non-matching paths or methods", :aggregate_failures do
        expect(described_class.match_metal_telemetry_route("PATCH", "/bb_tabulations/42"))
          .to eq([:billboard_update, "42"])
        expect(described_class.match_metal_telemetry_route("POST", "/bb_tabulations"))
          .to eq([:billboard_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/billboard_events/"))
          .to eq([:billboard_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/display_ad_events"))
          .to eq([:billboard_create, nil])
        expect(described_class.match_metal_telemetry_route("PUT", "/page_views/12345"))
          .to eq([:page_view_update, "12345"])
        expect(described_class.match_metal_telemetry_route("PATCH", "/page_views/12345"))
          .to eq([:page_view_update, "12345"])
        expect(described_class.match_metal_telemetry_route("POST", "/page_views"))
          .to eq([:page_view_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/fallback_activity_recorder"))
          .to eq([:ga_event_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/fallback_activity_recorder/"))
          .to eq([:ga_event_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/feed_events"))
          .to eq([:feed_events_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/feed_events/"))
          .to eq([:feed_events_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/feed_config_visits"))
          .to eq([:feed_config_visits_create, nil])
        expect(described_class.match_metal_telemetry_route("POST", "/feed_config_visits/"))
          .to eq([:feed_config_visits_create, nil])
        expect(
          [
            described_class.match_metal_telemetry_route("GET", "/bb_tabulations"),
            described_class.match_metal_telemetry_route("GET", "/feed_events"),
            described_class.match_metal_telemetry_route("PATCH", "/bb_tabulations/42/extra"),
          ],
        ).to eq([nil, nil, nil])
      end

      it "matches BillboardEvent.build_create_with_async_commit_sql across 1,000 randomized JSON payloads" do
        sample_now = Time.utc(2026, 11, 3, 18, 0, 0, 123_456)
        ascii_8bit_json = '{"billboard_event":{"billboard_id":555,"category":"impression","context_type":"home"}}'.b
        ascii_8bit_outcome = described_class.billboard_event_create_from_json_sql(
          ascii_8bit_json, 42, "US-NY".b, "Mozilla/5.0".b, false, sample_now
        )
        expect(ascii_8bit_outcome).to be_an(Array)
        expect(ascii_8bit_outcome.first).to include("'Mozilla/5.0'")

        ascii_8bit_insert = described_class.billboard_event_insert_sql(
          [
            555, "impression", "home", 42, nil, "US-NY".b, "Mozilla/5.0".b,
            1, 10, sample_now.tv_sec, sample_now.usec, true
          ],
        )
        expect(ascii_8bit_insert).to be_a(String)
        expect(ascii_8bit_insert).to include("'Mozilla/5.0'")

        rng = Random.new(20_261_110)
        categories = %w[impression click signup conversion invalid_cat]
        contexts = %w[home article email embed invalid_ctx]
        geos = [nil, "US-NY", "CA-ON", "O'Brien"]
        uas = [nil, "Mozilla/5.0 (Macintosh)", "Custom'Agent\\1.0"]

        1_000.times do |i|
          bb_id = [42, "99", "", nil, "not_an_int"].sample(random: rng)
          cat = categories.sample(random: rng)
          ctx = contexts.sample(random: rng)
          art_id = [nil, 100, "205", ""].sample(random: rng)
          is_embed = rng.rand < 0.25
          uid = is_embed || %w[signup conversion].include?(cat) ? nil : [nil, 77].sample(random: rng)
          geo = geos.sample(random: rng)
          ua = uas.sample(random: rng)
          now = Time.at(1_700_000_000 + rng.rand(0..100_000_000), rng.rand(1..999_999)).utc

          event_key = rng.rand < 0.8 ? "billboard_event" : "display_ad_event"
          payload = {
            event_key => {
              "billboard_id" => bb_id,
              "category" => cat,
              "context_type" => ctx,
              "article_id" => art_id
            }
          }
          json = JSON.generate(payload)

          outcome = described_class.billboard_event_create_from_json_sql(
            json, uid, geo, ua, is_embed, now
          )

          if bb_id.to_s.strip.empty?
            expect(outcome).to eq(:blank_id), "iteration #{i}: expected :blank_id for #{json}"
          else
            expected_sql = BillboardEvent.build_create_with_async_commit_sql(
              {
                billboard_id: bb_id.to_s,
                category: cat,
                context_type: is_embed ? BillboardEvent::CONTEXT_TYPE_EMBED : ctx,
                user_id: is_embed ? nil : uid,
                article_id: art_id.to_s.strip.empty? ? nil : art_id,
                geolocation: geo,
                user_agent: ua
              },
              now: now,
            )
            expect(outcome).to eq([expected_sql || :invalid, bb_id.to_s]), "iteration #{i}: json=#{json}"
          end
        end
      end

      it "extracts GA4 fallback page_view params and matches GaEventsController across 1,000 randomized payloads" do
        expect(described_class.extract_ga_event_params("", "https://dev.to", nil)).to eq(:invalid)
        expect(described_class.extract_ga_event_params("{bad", "https://dev.to", nil)).to eq(:invalid)
        expect(described_class.extract_ga_event_params('{"document_title":"\\u0041"}', "https://dev.to", 1)).to be_nil

        rng = Random.new(20_261_111)
        titles = [nil, "Hello World", "Forem \"Rust\" & Rails", "Path\\to\\doc\nline2", "日本語 🚀"]
        paths = [nil, "/", "/ben", "/ben/post-1?foo=bar"]
        langs = [nil, "en", "en-US", "fr-FR"]
        referrers = [nil, "https://dev.to/feed", "https://google.com/search?q=rust", "https://example.org/"]
        uas = [nil, "Mozilla/5.0 (Macintosh; Intel Mac OS X)", "Custom\"Agent\\1.0"]
        viewports = [nil, "900x1440", "800x600"]
        resolutions = [nil, "1080x1920", "1440x2560"]
        encodings = [nil, "UTF-8", "ISO-8859-1"]

        1_000.times do |i|
          app_url = rng.rand < 0.5 ? "https://dev.to" : "https://forem.test"
          user_id = rng.rand < 0.5 ? nil : rng.rand(1..500_000)
          payload = {
            "document_title" => titles.sample(random: rng),
            "document_path" => paths.sample(random: rng),
            "path" => paths.sample(random: rng),
            "user_language" => langs.sample(random: rng),
            "referrer" => referrers.sample(random: rng),
            "user_agent" => uas.sample(random: rng),
            "viewport_size" => viewports.sample(random: rng),
            "screen_resolution" => resolutions.sample(random: rng),
            "document_encoding" => encodings.sample(random: rng)
          }.compact

          json_body = JSON.generate(payload)
          actual = described_class.extract_ga_event_params(json_body, app_url, user_id)

          ref = payload["referrer"]
          expected = {
            "page_title" => payload["document_title"],
            "page_location" => payload["document_path"],
            "page_path" => payload["path"],
            "user_id" => user_id,
            "user_language" => payload["user_language"],
            "referrer" => ref && !ref.start_with?(app_url) ? ref : nil,
            "user_agent" => payload["user_agent"],
            "viewport_size" => payload["viewport_size"],
            "screen_resolution" => payload["screen_resolution"],
            "document_encoding" => payload["document_encoding"],
            "data_source" => "web"
          }

          expect(actual).to eq(expected), "iteration #{i}: json=#{json_body}"
        end
      end

      it "validates and normalizes FeedEvent batches and matches BulkUpsert#legacy_valid_events across 1,000 batches" do
        upsert_instance = FeedEvents::BulkUpsert.new([])
        rng = Random.new(20_261_112)
        categories = [
          :impression, :click, :reaction, :comment, :extended_pageview,
          "impression", "click", "extended_pageview",
          0, 1, 2, 3, 4, 5, "0", "1", :not_a_real_category, "", nil
        ]
        contexts = [
          FeedEvent::CONTEXT_TYPE_HOME,
          FeedEvent::CONTEXT_TYPE_TAG,
          FeedEvent::CONTEXT_TYPE_EMAIL,
          FeedEvent::CONTEXT_TYPE_SIDEBAR,
          "search",
          "invalid_ctx",
          "",
          nil,
        ]
        positions = [1, 4, 20, "7", 0, -3, "", nil]
        article_ids = [100, "205", 0, -1, nil]
        user_ids = [42, nil, 0, -5]
        feed_config_ids = [nil, 9, "12"]

        1_000.times do |i|
          batch = Array.new(rng.rand(1..8)) do
            ev_id = case rng.rand(4)
                    when 0 then SecureRandom.uuid
                    when 1 then SecureRandom.uuid.upcase
                    when 2 then "invalid-uuid"
                    end
            raw = {
              article_id: article_ids.sample(random: rng),
              article_position: positions.sample(random: rng),
              category: categories.sample(random: rng),
              context_type: contexts.sample(random: rng),
              user_id: user_ids.sample(random: rng),
              feed_config_id: feed_config_ids.sample(random: rng),
              event_id: ev_id
            }
            rng.rand < 0.5 ? raw.stringify_keys : raw
          end

          actual = described_class.validate_and_normalize_feed_events(batch)
          expected_models = upsert_instance.__send__(:legacy_valid_events, batch)
          expected = expected_models.map do |m|
            {
              article_position: m.article_position,
              category: m.category,
              context_type: m.context_type,
              article_id: m.article_id,
              user_id: m.user_id,
              feed_config_id: m.feed_config_id,
              event_id: m.event_id
            }
          end

          expect(actual).to eq(expected), "iteration #{i}: batch=#{batch.inspect}"
        end
      end

      it "encodes HS256 JWTs matching JWT.encode across 1,000 randomized payloads" do
        rng = Random.new(20_261_113)
        secrets = [
          Rails.application.secret_key_base,
          "short_secret",
          "a" * 128,
        ]
        1_000.times do |i|
          user_id = rng.rand(1..10_000_000)
          exp = rng.rand(1_700_000_000..1_900_000_000)
          secret = secrets.sample(random: rng)

          actual = described_class.encode_hs256_jwt(user_id, exp, secret)
          expected = JWT.encode({ user_id: user_id, exp: exp }, secret)
          expect(actual).to eq(expected), "iteration #{i}: user_id=#{user_id} exp=#{exp}"
        end
      end

      it "masks CSRF tokens matching Rails global CSRF token masking across 1,000 iterations" do
        rng = Random.new(20_261_114)
        1_000.times do |i|
          raw_real = rng.bytes(32)
          encoded_real = Base64.urlsafe_encode64(raw_real, padding: false)
          pad = rng.bytes(32)

          actual = described_class.mask_authenticity_token(encoded_real, pad)
          global_token = OpenSSL::HMAC.digest(OpenSSL::Digest.new("SHA256"), raw_real, "!real_csrf_token")
          xored = pad.bytes.zip(global_token.bytes).map { |a, b| (a ^ b).chr }.join
          expected = Base64.urlsafe_encode64(pad + xored, padding: false)

          expect(actual).to eq(expected), "iteration #{i}"
          expect(described_class.verify_authenticity_token(actual, encoded_real)).to be(true)
        end
      end

      it "parses AuthPass origins and CSP strings matching AuthPassController across 1,000 inputs" do
        auth_pass_controller = AuthPassController.new
        rng = Random.new(20_261_115)
        schemes = ["https://", "http://", "HTTPS://", "HTTP://", ""]
        hosts = ["forem.com", "Blog.MyOrg.com", "sub-1.dev.to", "the-other-domain.com"]
        ports = ["", ":80", ":443", ":3000", ":8443"]
        paths = ["", "/", "/auth_pass/iframe?passed_domain=test", "/some/path#frag"]

        1_000.times do |i|
          scheme = schemes.sample(random: rng)
          host = hosts.sample(random: rng)
          port = scheme.empty? ? "" : ports.sample(random: rng)
          path = scheme.empty? ? "" : paths.sample(random: rng)
          raw = "#{scheme}#{host}#{port}#{path}"

          actual = described_class.parse_auth_pass_origin(raw)
          expected = auth_pass_controller.__send__(:legacy_parse_origin_host_and_csp, raw)
          expect(actual).to eq(expected), "iteration #{i}: raw=#{raw}"
        end
      end

      it "builds base_data JSON and bulk follow JSON matching ActiveSupport::JSON.encode across 1,000 iterations" do
        follows_controller = FollowsController.new
        rng = Random.new(20_261_116)
        geos = [nil, "US-NY", "CA-ON", "DE"]

        1_000.times do |i|
          bcast = rng.rand < 0.5 ? nil : { title: "Hello <world> & #{i}", html: "<p>Test</p>" }.to_json
          token = Base64.urlsafe_encode64(rng.bytes(64), padding: false)

          if rng.rand < 0.5
            actual_base = described_class.build_base_data_json(
              broadcast: bcast,
              param: "authenticity_token",
              token: token,
            )
            expected_base = {
              broadcast: bcast,
              param: :authenticity_token,
              token: token
            }.to_json
          else
            u_json = { id: i + 1, name: "User <#{i}> & Co", trusted: rng.rand < 0.5 }.to_json
            geo = geos.sample(random: rng)
            optin = rng.rand < 0.5
            creator = rng.rand < 0.5
            actual_base = described_class.build_base_data_json(
              broadcast: bcast,
              param: "authenticity_token",
              token: token,
              user: u_json,
              client_geolocation: geo,
              default_email_optin_allowed: optin,
              creator: creator,
            )
            expected_base = {
              broadcast: bcast,
              param: :authenticity_token,
              token: token,
              user: u_json,
              client_geolocation: geo,
              default_email_optin_allowed: optin,
              creator: creator
            }.to_json
          end
          expect(actual_base).to eq(expected_base), "base_data iteration #{i}"

          viewer_id = rng.rand(1..50)
          is_user = rng.rand < 0.7
          len = rng.rand(1..12)
          ids = Array.new(len) { rng.rand(1..60) }
          fwd = Array.new(len) { rng.rand < 0.5 }
          rev = is_user ? Array.new(len) { rng.rand < 0.5 } : []

          actual_follow = described_class.resolve_bulk_follow_json(viewer_id, is_user, ids, fwd, rev)
          expected_follow = follows_controller.__send__(
            :legacy_resolve_bulk_follow, viewer_id, is_user, ids, fwd, rev
          ).to_json
          expect(actual_follow).to eq(expected_follow), "bulk_follow iteration #{i}"
        end
      end
    end
  end

  describe ".extract_liquid_embed_tags" do
    let(:liquid_tag_regex) { /\{%\s*([a-zA-Z0-9_]+)\s+(.*?)\s*%\}/ }

    let(:legacy_extract_liquid_embed_tags) do
      lambda do |content|
        stripped = content.to_s.gsub(/```.*?```/m, "").gsub(/`.*?`/, "")
        stripped.scan(liquid_tag_regex).map do |match|
          tag_name = match[0].downcase
          options = match[1].strip
          url = options.split.first || options
          [tag_name, url, options]
        end.uniq
      end
    end

    it "extracts deduplicated liquid tags while skipping fenced and inline code" do
      markdown = <<~MD
        Hello world!
        {% YOUTUBE synthetic_video %}
        {% user synthetic_user %}
        ```ruby
        {% youtube ignored_fenced %}
        ```
        Inline `{% tag ignored_inline %}` here.
        {% youtube synthetic_video %}
        {% embed https://example.com/synthetic_user/post extra_arg %}
      MD

      expect(described_class.extract_liquid_embed_tags(markdown)).to eq(
        legacy_extract_liquid_embed_tags.call(markdown),
      )
    end

    it "returns nil for non-String or invalid UTF-8 inputs" do
      expect(described_class.extract_liquid_embed_tags(nil)).to be_nil
      expect(described_class.extract_liquid_embed_tags(123)).to be_nil
      invalid = (+"{% user test %}\xFF").force_encoding(Encoding::UTF_8)
      expect(described_class.extract_liquid_embed_tags(invalid)).to be_nil
    end

    it "preserves first occurrence order and options when deduplicating many mixed-case tags" do
      tags = Array.new(4_096) { |i| "{% TAG synthetic#{i} %}" }
      markdown = (tags + tags.map(&:downcase) + ["{% tag synthetic0 extra %}"]).join("\n")

      expect(described_class.extract_liquid_embed_tags(markdown)).to eq(
        legacy_extract_liquid_embed_tags.call(markdown),
      )
    end

    it "handles long lines of unclosed tags in linear time while preserving nested and multiline matches" do
      unclosed_line = "{% tag x " * 16_000
      raw_wrapped = "{% raw %}\n#{unclosed_line}\n{% endraw %}"
      multiline_after_unclosed = "#{unclosed_line}\n{% user\nsynthetic_user %}\n{% tag opt1 opt2\n  %}"
      nested_multiline = "{% bad unclosed {% user\nsynthetic_user %}\n{% tag opt1 opt2\n  %}"

      [unclosed_line, raw_wrapped, multiline_after_unclosed, nested_multiline].each do |doc|
        expect(described_class.extract_liquid_embed_tags(doc)).to eq(
          legacy_extract_liquid_embed_tags.call(doc),
        )
      end
    end

    it "matches the Ruby reference across 1,000 randomized Markdown documents" do
      rng = Random.new(424_242)
      tag_names = %w[youtube USER twitter comment tag podcast organization org_posts embed]
      urls = %w[synthetic_video synthetic_user https://example.com/synthetic_user/hello test_org ruby]
      extras = ["", " foo", " bar baz", "   "]

      1_000.times do |i|
        parts = Array.new(rng.rand(1..8)) do
          case rng.rand(6)
          when 0
            "Plain text paragraph #{rng.rand(100)} 🚀"
          when 1
            "{% #{tag_names.sample(random: rng)} #{urls.sample(random: rng)}#{extras.sample(random: rng)} %}"
          when 2
            "```ruby\n{% #{tag_names.sample(random: rng)} #{urls.sample(random: rng)} %}\n```"
          when 3
            "`{% #{tag_names.sample(random: rng)} #{urls.sample(random: rng)} %}`"
          when 4
            "{% #{tag_names.sample(random: rng)} \n #{urls.sample(random: rng)} %}"
          else
            "Unclosed `backtick or {% broken tag"
          end
        end
        doc = parts.join("\n")

        actual = described_class.extract_liquid_embed_tags(doc)
        expected = legacy_extract_liquid_embed_tags.call(doc)
        expect(actual).to eq(expected), "iteration #{i}: doc=#{doc.inspect}"
      end
    end
  end

  describe ".extract_markdown_webpage_urls" do
    let(:url_regex) { %r{https?://[^\s<>"{}|\\^`\[\]]+} }

    let(:legacy_extract_webpage_urls) do
      lambda do |content|
        stripped = content.to_s
          .gsub(/```.*?```/m, "")
          .gsub(/`.*?`/, "")
          .gsub(/\{%.*?%\}/, "")
        urls = stripped.scan(url_regex)
        urls.map! { |u| u.gsub(/[.,:;!?)]+$/, "") }
        urls.uniq
      end
    end

    it "extracts deduplicated URLs outside code and liquid tags and strips trailing punctuation" do
      markdown = <<~MD
        Visit [Example](https://example.com/path?a=1&b=2)!
        Or http://test.org/doc, and https://example.com/path?a=1&b=2.
        ```
        https://ignored-fence.com/a
        ```
        Inline `https://ignored-inline.com/b` and {% embed https://ignored-liquid.com/c %}.
      MD

      expect(described_class.extract_markdown_webpage_urls(markdown)).to eq(
        legacy_extract_webpage_urls.call(markdown),
      )
    end

    it "returns nil for non-String or invalid UTF-8 inputs" do
      expect(described_class.extract_markdown_webpage_urls(nil)).to be_nil
      invalid = (+"https://example.com\xFF").force_encoding(Encoding::UTF_8)
      expect(described_class.extract_markdown_webpage_urls(invalid)).to be_nil
    end

    it "preserves first occurrence order for many unique and repeated URLs" do
      urls = Array.new(4_096) { |i| "https://example.com/page#{i}" }
      markdown = (urls + urls.reverse).join(" ")

      expect(described_class.extract_markdown_webpage_urls(markdown)).to eq(urls)
    end

    it "matches the Ruby reference across 1,000 randomized Markdown documents" do
      rng = Random.new(424_243)
      hosts = %w[https://example.com http://dev.to https://rust-lang.org/learn http://test.io/a/b]
      puncts = ["", ".", ",", ":", ";", "!", "?", ")", ").", "?!"]

      1_000.times do |i|
        parts = Array.new(rng.rand(1..8)) do
          url = "#{hosts.sample(random: rng)}/#{rng.rand(20)}#{puncts.sample(random: rng)}"
          case rng.rand(6)
          when 0
            "Check out #{url} in text"
          when 1
            "[link](#{url})"
          when 2
            "```\n#{url}\n```"
          when 3
            "`#{url}`"
          when 4
            "{% embed #{url} %}"
          else
            "Unclosed `#{url} or http:// or https://."
          end
        end
        doc = parts.join("\n")

        actual = described_class.extract_markdown_webpage_urls(doc)
        expected = legacy_extract_webpage_urls.call(doc)
        expect(actual).to eq(expected), "iteration #{i}: doc=#{doc.inspect}"
      end
    end
  end

  describe ".extract_markdown_and_html_image_urls" do
    let(:legacy_extract_image_urls) do
      lambda do |markdown_text, stored_image_url|
        markdown_pattern = /!\[.*?\]\((.*?)\)/
        html_pattern = /<img.*?src=["'](.*?)["']/
        all_urls = markdown_text.scan(markdown_pattern).flatten + markdown_text.scan(html_pattern).flatten
        all_urls.reject { |url| !stored_image_url.empty? && url.include?(stored_image_url) }.uniq
      end
    end

    it "extracts markdown and HTML image URLs in order while excluding stored S3 URLs" do
      s3_prefix = "https://synthetic-bucket.s3.amazonaws.com"
      md = <<~MD
        ![alt](https://example.com/a.png)
        ![stored](#{s3_prefix}/uploads/1.png)
        <img alt="b" src="https://example.com/b.jpg">
        <img src='https://example.com/a.png'>
        <img src="#{s3_prefix}/uploads/2.jpg">
      MD

      expect(described_class.extract_markdown_and_html_image_urls(md, s3_prefix)).to eq(
        legacy_extract_image_urls.call(md, s3_prefix),
      )
    end

    it "returns nil for non-String or invalid UTF-8 inputs" do
      expect(described_class.extract_markdown_and_html_image_urls(nil, "")).to be_nil
      expect(described_class.extract_markdown_and_html_image_urls("![a](b)", nil)).to be_nil
    end

    it "matches Ruby for long image lines, duplicates, exclusions, and newline boundaries" do
      images = Array.new(4_096) { |i| "![alt](https://example.com/image#{i}.png)" }.join(" ")
      html = Array.new(4_096) { |i| "<img src='https://example.com/image#{i}.png'>" }.join(" ")
      markdown = "#{html}\n![broken\n](ignored) #{images}\n<img src='broken\nignored'>\n" \
                 "<img src='https://example.com/last.png'>\n#{images}"
      excluded = "https://example.com/image0.png"

      expect(described_class.extract_markdown_and_html_image_urls(markdown, excluded)).to eq(
        legacy_extract_image_urls.call(markdown, excluded),
      )
    end

    it "matches the Ruby reference across 1,000 randomized inputs" do
      rng = Random.new(424_244)
      s3_prefix = "https://my-bucket.s3.amazonaws.com"
      urls = [
        "https://example.com/img1.png",
        "https://example.com/img2.gif",
        "#{s3_prefix}/uploads/stored.png",
        "/relative/path.jpg",
        "",
      ]

      1_000.times do |i|
        parts = Array.new(rng.rand(1..8)) do
          u = urls.sample(random: rng)
          case rng.rand(5)
          when 0
            "![alt #{rng.rand(10)}](#{u})"
          when 1
            "<img alt=\"x\" src=\"#{u}\">"
          when 2
            "<img data-src=foo src='#{u}' width='100'>"
          when 3
            "![unclosed](#{u}"
          else
            "<img malformed src=#{u}> plain text"
          end
        end
        doc = parts.join("\n")

        actual = described_class.extract_markdown_and_html_image_urls(doc, s3_prefix)
        expected = legacy_extract_image_urls.call(doc, s3_prefix)
        expect(actual).to eq(expected), "iteration #{i}: doc=#{doc.inspect}"
      end
    end
  end

  describe ".clean_tag_list" do
    let(:legacy_clean_tag_list) do
      lambda do |string|
        string = string.to_s
        next [] if string.blank?

        string.downcase.split(",").map do |t|
          t.strip.delete(" ").gsub(/[^[:alnum:]]/i, "")
        end
      end
    end

    it "cleans ASCII and supported Unicode tag lists and returns nil for out-of-domain codepoints" do
      %w[
        ruby,rails,webdev
        Optimización,Καλημέρα,Français
      ].each do |input|
        expect(described_class.clean_tag_list(input)).to eq(legacy_clean_tag_list.call(input))
      end

      expect(described_class.clean_tag_list("")).to eq([])
      expect(described_class.clean_tag_list("   \t\n ")).to eq([])
      expect(described_class.clean_tag_list(",,,")).to eq([])
      expect(described_class.clean_tag_list("tag², other")).to be_nil
      expect(described_class.clean_tag_list("İstanbul")).to be_nil
    end

    it "matches the Ruby reference across 1,000 randomized tag list strings" do
      rng = Random.new(424_245)
      tokens = [
        "Ruby", "w o r d", "a-pp-le", "w0rd", "app|3", "&!tes4@#$%^&*",
        "Optimización", "Καλημέρα", "Français", "", "   ", "tag²", "🚀rust"
      ]

      1_000.times do |i|
        input = Array.new(rng.rand(0..6)) { tokens.sample(random: rng) }.join(",")
        input += "," * rng.rand(0..2)

        actual = described_class.clean_tag_list(input)
        expected = legacy_clean_tag_list.call(input)
        if actual.nil?
          # Verify out-of-domain fallback produces the exact reference result
          expect(ActsAsTaggableOn::TagParser.new(input).__send__(:clean, input)).to eq(expected)
        else
          expect(actual).to eq(expected), "iteration #{i}: input=#{input.inspect}"
        end
      end
    end
  end

  describe ".match_first_flare_tag" do
    let(:canonical_flare_tags) do
      %w[discuss help explainlikeimfive watercooler]
    end

    let(:legacy_match_first_flare_tag) do
      lambda do |cached_tag_list, allowed_tags = nil|
        flare_tags = (allowed_tags || canonical_flare_tags).to_set
        tags = cached_tag_list.to_s.split(", ")
        flare_tags.intersection(tags).first
      end
    end

    it "matches the first flare tag in cached_tag_list order and returns false when none match" do
      expect(described_class.match_first_flare_tag("ruby, discuss, watercooler", nil)).to eq("discuss")
      expect(described_class.match_first_flare_tag("watercooler, discuss", nil)).to eq("watercooler")
      expect(described_class.match_first_flare_tag("ruby, rails, webdev", nil)).to be(false)
      expect(described_class.match_first_flare_tag("", nil)).to be(false)
      expect(described_class.match_first_flare_tag(nil, nil)).to be(false)
      expect(described_class.match_first_flare_tag("custom, discuss", %w[custom])).to eq("custom")
    end

    it "returns nil for out-of-domain inputs so callers fall back cleanly" do
      subclass_str = Class.new(String).new("ruby, discuss")
      expect(described_class.match_first_flare_tag(subclass_str, nil)).to be_nil
      expect(described_class.match_first_flare_tag(123, nil)).to be_nil
      expect(described_class.match_first_flare_tag("ruby, discuss", [123])).to be_nil
    end

    it "matches the Ruby reference across 1,000 randomized cached_tag_list strings" do
      rng = Random.new(424_242)
      pool = %w[ruby rails javascript webdev discuss help explainlikeimfive watercooler ai rust go] + ["", " "]

      1_000.times do |i|
        raw = Array.new(rng.rand(0..6)) { pool.sample(random: rng) }.join(", ")
        raw += ", " * rng.rand(0..2)
        allowed = rng.rand(2).zero? ? nil : pool.sample(rng.rand(0..5), random: rng).reject(&:empty?)

        actual = described_class.match_first_flare_tag(raw, allowed)
        expected = legacy_match_first_flare_tag.call(raw, allowed)
        expect(actual).to eq(expected || false), "iteration #{i}: raw=#{raw.inspect} allowed=#{allowed.inspect}"
      end
    end
  end

  describe ".match_articles_flare_tags" do
    let(:canonical_flare_set) do
      %w[discuss help explainlikeimfive watercooler].to_set
    end

    let(:legacy_match_articles_flare_tags) do
      lambda do |pairs|
        result = Hash.new { |hash, key| hash[key] = [] }
        pairs.each do |article_id, cached_tag_list|
          next if cached_tag_list.nil? || cached_tag_list.strip.empty?

          tags = cached_tag_list.split(", ")
          flare_tag = canonical_flare_set.intersection(tags).first
          next if flare_tag.blank?

          result[flare_tag] << article_id
        end
        result
      end
    end

    it "groups article IDs by their first matched flare tag in first-seen tag order" do
      pairs = [
        [10, "ruby, watercooler, discuss"],
        [20, "rails, discuss"],
        [30, "javascript, webdev"],
        [40, "help, watercooler"],
        [50, "discuss, help"],
        [60, nil],
        [70, "   "],
      ]

      expect(described_class.match_articles_flare_tags(pairs)).to eq(
        "watercooler" => [10],
        "discuss" => [20, 50],
        "help" => [40],
      )
      expect(described_class.match_articles_flare_tags(pairs)).to eq(
        legacy_match_articles_flare_tags.call(pairs),
      )
    end

    it "returns nil for out-of-domain pair arrays so Homepage::FetchTagFlares falls back cleanly" do
      expect(described_class.match_articles_flare_tags(nil)).to be_nil
      expect(described_class.match_articles_flare_tags(["not_a_pair"])).to be_nil
      expect(described_class.match_articles_flare_tags([[1, 123]])).to be_nil
    end

    it "matches the Ruby reference across 1,000 randomized article batches" do
      rng = Random.new(424_242)
      pool = %w[ruby rails webdev discuss help explainlikeimfive watercooler beginners career]

      1_000.times do |i|
        pairs = Array.new(rng.rand(0..25)) do |idx|
          tag_list = if rng.rand(6).zero?
                       [nil, "", "   "].sample(random: rng)
                     else
                       Array.new(rng.rand(1..5)) { pool.sample(random: rng) }.join(", ")
                     end
          [idx + 1, tag_list]
        end

        actual = described_class.match_articles_flare_tags(pairs)
        expected = legacy_match_articles_flare_tags.call(pairs)
        expect(actual).to eq(expected), "iteration #{i}: pairs=#{pairs.inspect}"
      end
    end
  end

  describe ".build_relevancy_lever_sql and .build_variant_relevancy_score_sql" do
    let(:lever_struct) do
      Struct.new(
        :key,
        :user_required,
        :select_fragment,
        :joins_fragments,
        :group_by_fragment,
        :cases,
        :fallback,
        :query_parameters,
        keyword_init: true,
      )
    end

    let(:legacy_build_lever_sql) do
      lambda do |select_fragment, cases, fallback|
        lines = ["(CASE #{select_fragment}"]
        cases.each do |value, factor|
          lines << "WHEN #{value.to_i} THEN #{factor.to_f}"
        end
        lines << "ELSE #{fallback.to_f} END)"
        lines.join("\n")
      end
    end

    let(:legacy_build_variant_sql) do
      lambda do |levers, has_user, minimize_ai|
        parts = []
        levers.each do |lever|
          next if lever.user_required && !has_user

          parts << legacy_build_lever_sql.call(lever.select_fragment, lever.cases, lever.fallback)
        end
        if minimize_ai
          parts << "(CASE WHEN articles.ai_disclosure_level = 3 THEN -15.0 " \
                   "WHEN articles.ai_disclosure_level = 5 THEN -30.0 ELSE 0.0 END)"
        end
        parts.join(" * \n")
      end
    end

    it "formats single-lever and multi-lever relevancy SQL and returns nil for out-of-domain inputs" do
      sql = described_class.build_relevancy_lever_sql(
        "COUNT(reactions.id)",
        [[0, 0.9], [1, 1.0], [5, 1.25]],
        1.5,
      )
      expect(sql).to eq(
        "(CASE COUNT(reactions.id)\nWHEN 0 THEN 0.9\nWHEN 1 THEN 1.0\nWHEN 5 THEN 1.25\nELSE 1.5 END)",
      )

      # Placeholder '?' in select_fragment must defer to ActiveRecord::Sanitization
      expect(described_class.build_relevancy_lever_sql("COUNT(?)", [[0, 1.0]], 1.0)).to be_nil
      # Scientific-notation float must defer to Ruby
      expect(described_class.build_relevancy_lever_sql("COUNT(id)", [[0, 1e-6]], 1.0)).to be_nil
      expect(described_class.build_relevancy_lever_sql("COUNT(id)", [[0, Float::NAN]], 1.0)).to be_nil
    end

    it "matches the Ruby reference across 1,000 randomized lever configurations" do
      rng = Random.new(424_242)
      fragments = [
        "COUNT(DISTINCT reactions.id)",
        "articles.public_reactions_count",
        "DATE_PART('day', :now - articles.published_at)::integer",
        "COUNT(user_subscriptions.id)",
      ]
      factors = [0.0, 0.01, 0.1, 0.25, 0.5, 0.85, 1.0, 1.08, 1.5, 2.0, -15.0, -30.0, 100.25]

      1_000.times do |i|
        has_user = rng.rand(2).zero?
        minimize_ai = rng.rand(2).zero?
        levers = Array.new(rng.rand(1..6)) do |idx|
          cases = Array.new(rng.rand(0..5)) { [rng.rand(-5..30), factors.sample(random: rng)] }
          lever_struct.new(
            key: :"lever_#{idx}",
            user_required: rng.rand(3).zero?,
            select_fragment: fragments.sample(random: rng),
            joins_fragments: [],
            group_by_fragment: nil,
            cases: cases,
            fallback: factors.sample(random: rng),
            query_parameters: {},
          )
        end

        actual = described_class.build_variant_relevancy_score_sql(levers, has_user, minimize_ai)
        expected = legacy_build_variant_sql.call(levers, has_user, minimize_ai)
        expect(actual).to eq(expected), "iteration #{i}: actual=#{actual.inspect} expected=#{expected.inspect}"
      end
    end
  end

  describe "Tier 3 Billboard & Geolocation Rust Kernels" do
    let(:legacy_classify_browser_context) do
      lambda do |ua|
        case ua
        when /DEV-Native-ios|DEV-Native-android|ForemWebView/
          :mobile_in_app
        when /Mobile|iPhone|Android/
          :mobile_web
        when /Windows|Macintosh|Mac OS X|Linux/
          :desktop
        else
          :unknown
        end
      end
    end

    let(:legacy_extract_viewer_country) do
      lambda do |geo|
        country = geo.to_s.split(Geolocation::ISO3166_SEPARATOR).first
        country if country&.match?(/\A[A-Z]{2}\z/)
      end
    end

    it "matches browser_context_ads classification across 1,000 randomized User-Agent strings" do
      rng = Random.new(20_261_108)
      tokens = [
        "DEV-Native-ios", "DEV-Native-android", "ForemWebView",
        "Mobile", "iPhone", "Android",
        "Windows", "Macintosh", "Mac OS X", "Linux",
        "Mozilla/5.0", "AppleWebKit/537.36", "Chrome/125.0", "Safari/537.36", "curl/8.4.0", ""
      ]

      1_000.times do |i|
        ua = Array.new(rng.rand(0..5)) { tokens.sample(random: rng) }.join(" ")
        expected = legacy_classify_browser_context.call(ua)
        actual = described_class.classify_billboard_browser_context(ua)
        expect(actual).to eq(expected), "iteration #{i}: ua=#{ua.inspect}"
      end

      expect(described_class.classify_billboard_browser_context(nil)).to be_nil
      expect(described_class.classify_billboard_browser_context(123)).to be_nil
    end

    it "matches Geolocation.legacy_code_covered_by? and viewer_country across 1,000 randomized inputs" do
      rng = Random.new(20_261_109)
      code_pool = [
        "US", "US-CA", "US-NY", "CA", "CA-ON", "CA-QC", "USA", "U",
        " us-ca ", " ca ", "", "   ", "us-ny", "-US", "US-", "US\n", nil
      ]
      entry_pool = ["US", "US-CA", "CA", "CA-ON", " us ", " ca-qc ", "U", "", "  ", nil]

      1_000.times do |i|
        code = code_pool.sample(random: rng)
        geo_codes = Array.new(rng.rand(0..5)) { entry_pool.sample(random: rng) }

        expected_cov = Geolocation.__send__(:legacy_code_covered_by?, code, geo_codes)
        actual_cov = described_class.geolocation_code_covered_by?(code, geo_codes)
        expect(actual_cov).to eq(expected_cov), "iteration #{i}: code=#{code.inspect} geos=#{geo_codes.inspect}"
        expect(Geolocation.code_covered_by?(code, geo_codes)).to eq(expected_cov)

        expected_country = legacy_extract_viewer_country.call(code)
        raw_country = described_class.extract_viewer_country(code)
        actual_country = raw_country == false ? nil : raw_country
        expect(actual_country).to eq(expected_country), "iteration #{i}: code=#{code.inspect}"
      end
    end

    it "matches tag clause, role filter, weighted random, and new_only SQL builders across 1,000 inputs",
       :aggregate_failures do
      rng = Random.new(20_261_110)
      tag_pool = %w[ruby rails rust javascript webdev discuss ai o'brien]
      role_pool = %w[admin super_admin trusted tag_moderator base_subscriber]
      base_sql = 'SELECT "display_ads".* FROM "display_ads" WHERE "display_ads"."approved" = TRUE'

      1_000.times do |i|
        tags = tag_pool.sample(rng.rand(1..6), random: rng)
        inc_untagged = rng.rand(2).zero?
        opt = rng.rand(2).zero?
        tag_sql = described_class.build_billboard_tag_clause_sql(tags, inc_untagged, opt)
        expect(tag_sql).to be_a(String)
        if opt
          expect(tag_sql).to include("tags_array && ARRAY[")
        else
          expect(tag_sql).to include("cached_tag_list ~ '[[:<:]]")
        end
        expect(tag_sql.include?('"display_ads"."cached_tag_list" = \'\'')).to eq(inc_untagged), "iteration #{i}"

        roles = role_pool.sample(rng.rand(0..4), random: rng)
        role_sql = described_class.build_billboard_role_filter_sql(roles)
        if roles.empty?
          expect(role_sql).to eq("target_role_names IS NULL OR cardinality(target_role_names) = 0")
        else
          expect(role_sql).to include("target_role_names && ARRAY[")
          expect(role_sql).to include("NOT exclude_role_names && ARRAY[")
        end

        aid = rng.rand(2).zero? ? nil : rng.rand(1..10_000)
        low_imp = rng.rand(2).zero? ? nil : rng.rand(100..5_000)
        rval = rng.rand.round(6)
        weighted_sql = described_class.build_billboard_weighted_random_sql(base_sql, aid, low_imp, rval)
        expect(weighted_sql).to include("WITH base AS (#{base_sql})")
        expect(weighted_sql).to include("WHERE running_weight >= #{rval} * total_weight")

        new_only_sql = described_class.build_billboard_new_only_sql(base_sql, 1000, rng.rand(1..15))
        expect(new_only_sql).to include("WHERE impressions_count < 1000 ORDER BY RANDOM() LIMIT 1")
      end
    end

    it "produces identical results between Billboards::FilteredAdsQuery native call and legacy_call" do
      bb_untagged = create(:billboard, placement_area: "feed_first", approved: true, published: true)
      bb_tagged = create(:billboard, placement_area: "feed_first", approved: true, published: true, tag_list: "ruby")
      bb_desktop = create(
        :billboard,
        placement_area: "feed_first",
        approved: true,
        published: true,
        browser_context: :desktop,
      )

      scenarios = [
        { area: "feed_first", user_signed_in: false, fully_cached: true },
        {
          area: "feed_first",
          user_signed_in: true,
          user_id: 42,
          user_tags: %w[ruby rails],
          role_names: %w[trusted],
          user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
          cookies_allowed: true
        },
        {
          area: "feed_first",
          user_signed_in: false,
          article_id: 99,
          article_tags: %w[ruby],
          user_agent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Mobile"
        },
      ]

      scenarios.each do |opts|
        native_ids = Billboards::FilteredAdsQuery.new(**opts).call.ids
        legacy_ids = Billboards::FilteredAdsQuery.new(**opts).__send__(:legacy_call).ids
        expect(native_ids).to eq(legacy_ids)
      end

      expect([bb_untagged.id, bb_tagged.id, bb_desktop.id]).not_to be_empty
    end
  end

  describe "syntax highlighting and Rouge registry replacement" do
    it "exposes all 228 canonical Rouge tags and human-readable titles", :aggregate_failures do
      tags = described_class.syntax_supported_language_tags
      criteria = described_class.syntax_language_criteria

      expect(tags.size).to eq(228)
      expect(tags).to eq(tags.uniq.sort)
      expect(criteria.size).to eq(228)
      expect(criteria.keys).to eq(tags)

      tags.each do |tag|
        expect(described_class.syntax_lexer_tag(tag)).to eq(tag)
        expect(described_class.syntax_normalize_language(tag)).to eq(tag)
        expect(criteria[tag]).to be_a(String).and be_present
      end
    end

    it "resolves aliases, CGI options, and guess heuristics across the language registry", :aggregate_failures do
      alias_expectations = {
        "js" => "javascript",
        "ts" => "typescript",
        "py" => "python",
        "rb" => "ruby",
        "rs" => "rust",
        "c++" => "cpp",
        "sh" => "shell",
        "bash" => "shell",
        "zsh" => "shell",
        "yml" => "yaml",
        "md" => "markdown",
        "golang" => "go",
        "objc" => "objective_c",
        "text" => "plaintext",
        "plain" => "plaintext"
      }

      alias_expectations.each do |alias_name, canonical|
        expect(described_class.syntax_lexer_tag(alias_name)).to eq(canonical)
        expect(described_class.syntax_normalize_language("```#{alias_name}\n")).to eq(canonical)
      end

      expect(described_class.syntax_lexer_tag("nonexistent_lang")).to be_nil
      expect(described_class.syntax_normalize_language("nonexistent_lang")).to eq("plaintext")
      expect(described_class.syntax_normalize_language(nil)).to eq("plaintext")

      expect(described_class.syntax_find_fancy_tag("ruby?start_inline=1", "puts 1")).to eq("ruby")
      expect(described_class.syntax_find_fancy_tag("?mimetype=text/x-ruby", "puts 1")).to be_nil
      expect(described_class.syntax_find_fancy_tag("guess?mimetype=application/json", "{}")).to eq("json")
      expect(described_class.syntax_find_fancy_tag("guess", "#!/usr/bin/env ruby\nputs 1")).to eq("ruby")
      expect(described_class.syntax_find_fancy_tag("guess", "#!/bin/sh\necho 1")).to eq("shell")
      expect(described_class.syntax_find_fancy_tag("guess", "<!DOCTYPE html><html></html>")).to eq("html")
      expect(described_class.syntax_find_fancy_tag("guess", "<?xml version=\"1.0\"?><root/>")).to eq("xml")
      expect(described_class.syntax_find_fancy_tag("guess", "# vim: set ft=python:")).to eq("python")
      expect(described_class.syntax_find_fancy_tag("guess", "# -*- mode: elixir -*-")).to eq("elixir")
    end

    it "matches Ruby File.extname semantics for syntax_language_from_path across 1,000 randomized paths",
       :aggregate_failures do
      rng = Random.new(20_261_111)
      ext_pool = %w[rb py js ts tsx jsx rs go c cpp h java kt swift php sh sql html css scss json yml toml md diff ex]
      dir_pool = ["", "app/models/", "src/components/", "  /usr/local/src/", "./a/b.c/"]
      suffix_pool = ["", "///", "  extra_arg", "\t--flag"]

      legacy_extname = lambda do |path|
        token = path.to_s.strip.split.first.to_s
        return if token.empty? || token.include?("\0")

        ext = File.extname(token).delete_prefix(".")
        return if ext.empty?

        described_class.syntax_lexer_tag(ext)
      end

      1_000.times do |i|
        dir = dir_pool.sample(random: rng)
        ext = ext_pool.sample(random: rng)
        sfx = suffix_pool.sample(random: rng)
        path = case rng.rand(6)
               when 0
                 "#{dir}file_#{i}.#{ext}#{sfx}"
               when 1
                 "#{dir}.dotfile_#{ext}"
               when 2
                 "#{dir}..#{ext}"
               when 3
                 "#{dir}...#{ext}"
               when 4
                 "#{dir}no_extension_#{i}"
               else
                 "bad\0path.rb"
               end

        expect(described_class.syntax_language_from_path(path)).to eq(legacy_extname.call(path)),
                                                                   "mismatch at #{i} for path=#{path.inspect}"
      end
    end

    it "highlights code blocks across all 228 languages and 1,000 randomized inputs without unescaped HTML",
       :aggregate_failures do
      rng = Random.new(20_261_112)
      tags = described_class.syntax_supported_language_tags
      snippets = [
        "def greet(name = \"<script>&</script>\")\n  @count ||= 42\n  puts :hello\nend",
        "import React from 'react';\nexport const App = () => <div title=\"a&b\" class={cls} {...props}>{42}</div>;",
        "import UiList from 'app';\n<template foo={bar}><UiList @x={{1}} @y={2} /></template>",
        "pub fn main<'a>(x: &'a str) -> Result<u64, String> { println!(\"{}\", x); Ok(0x2a) }",
        "SELECT u.id, COUNT(*) FROM users u WHERE u.name = 'O''Brien & <co>' -- comment\nGROUP BY u.id;",
        "--- a/app.rb\n+++ b/app.rb\n@@ -1,2 +1,2 @@\n-old <tag>\n+new & improved",
        "{\"key\": \"<value>&more\", \"count\": -12.34e5, \"active\": true, \"nil_val\": null}",
        "all:\n    echo \"hello <world> & $USER\" && echo $ $$ $-\n$ npm install\n# comment",
        "$ curl -s https://example.com | grep 'foo$' && printf $'\\n' $\"done\" $",
        "<div class={cls} data-empty={} broken={><span title='<img src=x>'>{x}</span></div>",
        "{----% raw %----}\n{{ liquid_var }}\n{----% endraw %----}",
        "日本語 🚀 /* multi\nline */ // single <img src=x onerror=alert(1)>",
      ]

      1_000.times do |i|
        code = Array.new(rng.rand(1..3)) { snippets.sample(random: rng) }.join("\n")
        lang = rng.rand(5).zero? ? nil : tags.sample(random: rng)

        html = described_class.syntax_highlight_html(code, lang)
        block = described_class.syntax_highlight_code_block(code, lang)

        expect(html).to be_a(String), "nil html at #{i}"
        expect(html).not_to include("<script>"), "unescaped <script> at #{i} (lang=#{lang})"
        expect(html).not_to include("<img"), "unescaped <img at #{i} (lang=#{lang})"

        expected_tag = lang || "plaintext"
        expect(block).to start_with(%(<div class="highlight"><pre class="highlight #{expected_tag}"><code>))
        expect(block).to end_with("</code></pre></div>")

        if code.include?("{----% raw %----}")
          unescaped = described_class.unescape_raw_tag_in_codeblocks(block)
          expect(unescaped).not_to include("----"), "raw tag unescape failed at #{i} for lang=#{lang}"
        end
      end

      invalid_utf8 = (+"\xFF\xFE").force_encoding(Encoding::UTF_8)
      expect(described_class.syntax_highlight_html(invalid_utf8, "ruby")).to be_nil
      expect(described_class.syntax_highlight_code_block(invalid_utf8, "ruby")).to be_nil
    end

    it "terminates cleanly on bare shell `$` prompts and single-brace `{...}` markup attributes",
       :aggregate_failures do
      shell_prompt = "$ npm install\n$ echo $ && echo $$ $- $\"ok\" $'\\n'\ngrep 'end$' file.txt\n"
      %w[shell bash sh zsh console make].each do |lang|
        html = described_class.syntax_highlight_code_block(shell_prompt, lang)
        expect(html).to include("npm install")
        expect(html).to include('<span class="nv">$$</span>')
        expect(html).to include('<span class="nv">$-</span>')
      end

      single_brace_markup = "<div class={cls} {...props} empty={} unclosed={>\n  <a href={url}>{text}</a>\n</div>\n"
      %w[html xml erb liquid vue svelte handlebars].each do |lang|
        html = described_class.syntax_highlight_code_block(single_brace_markup, lang)
        expect(html).to include('<span class="na">class</span>')
        expect(html).to include('<span class="p">{</span>')
        expect(html).to include('<span class="p">}</span>')
      end

      ember_markup = "<template foo={cls} {...attrs}>\n#{single_brace_markup}</template>\n"
      %w[gjs gts].each do |lang|
        html = described_class.syntax_highlight_code_block(ember_markup, lang)
        expect(html).to include('<span class="k">template</span>')
        expect(html).to include('<span class="na">foo</span>')
        expect(html).to include('<span class="na">class</span>')
        expect(html).to include('<span class="p">{</span>')
      end
    end
  end

  describe "social image generation pipeline (Images::GenerateSocialImageMagickally)" do
    before { Images::GenerateSocialImageMagickally }

    let(:bold_font) { Images::BOLD_FONT_PATH }
    let(:medium_font) { Images::MEDIUM_FONT_PATH }
    let(:logo_path) { Rails.root.join("spec/fixtures/files/podcast.png").to_s }
    let(:avatar_path) { Rails.root.join("spec/fixtures/files/800x600.png").to_s }
    let(:mask_path) { Images::ROUNDED_MASK_PATH }

    it "decodes PNG, JPEG, GIF, and cached mask assets and rejects corrupt bytes", :aggregate_failures do
      logo = described_class.social_image_open(logo_path)
      expect(logo).to be_a(ForemNative::SocialCanvas)
      expect(logo.width).to be > 0
      expect(logo.height).to be > 0
      expect(logo.destroyed?).to be(false)

      mask1 = described_class.social_image_open(mask_path)
      mask2 = described_class.social_image_open(mask_path)
      expect([mask1.width, mask1.height]).to eq([mask2.width, mask2.height])
      mask1.destroy!
      expect(mask1.destroyed?).to be(true)
      expect(mask2.destroyed?).to be(false)
      expect { mask1.to_png }.to raise_error(RuntimeError, /destroyed/)

      expect { described_class.social_image_decode("not-an-image") }
        .to raise_error(ArgumentError, /invalid image/)
    ensure
      logo&.destroy!
      mask2&.destroy!
    end

    it "renders label and caption text with word-wrapping and empty-string handling", :aggregate_failures do
      label = described_class.social_image_render_text("label", "Jane Doe", bold_font, 28, "black")
      expect(label.width).to be_between(120, 145)
      expect(label.height).to be_between(35, 45)

      blank = described_class.social_image_render_text("label", "\u00A0", bold_font, 28, "black")
      expect(blank.width).to be >= 1
      expect(blank.height).to be >= 1

      caption = described_class.social_image_render_text(
        "caption",
        "Rust native social card generation eliminates ImageMagick CLI process spawns in Sidekiq.",
        bold_font,
        42,
        "#000000",
        width: 806,
      )
      expect(caption.width).to eq(806)
      expect(caption.height).to be > 80
    ensure
      label&.destroy!
      blank&.destroy!
      caption&.destroy!
    end

    it "renders complete 1200x627 article and profile social cards end-to-end and encodes 8-bit RGB PNGs",
       :aggregate_failures do
      blobs = [
        [20, 30, 120, 80, "#12004a"],
        [180, 90, 140, 100, "#ff4545"],
        [310, 150, 110, 75, "#6aa9ff"],
      ]
      bg = described_class.social_image_draw_background("#3333ff", blobs)
      expect([bg.width, bg.height]).to eq([1200, 627])

      described_class.social_image_draw_window(bg)
      logo = described_class.social_image_open(logo_path)
      avatar = described_class.social_image_open(avatar_path)
      mask = described_class.social_image_open(mask_path)
      quote = described_class.social_image_render_text(
        "caption", "Fast, deterministic social card rendering in Rust.", bold_font, 48, "black", width: 806
      )
      name = described_class.social_image_render_text("label", "Jane Doe", bold_font, 28, "black")
      meta = described_class.social_image_render_text("label", "Nov 9  \u00B7  4 min read", medium_font, 22, "#525252")

      described_class.social_image_add_logo(bg, logo)
      described_class.social_image_add_quote(bg, quote, bold_font, "#0033ff")
      # Verify the opening quote mark renders inside the window body (y = 149..185),
      # never overlapping the title bar (y <= 126).
      title_bar_accent_pixels = (80..126).sum do |y|
        (125..200).count do |x|
          r, g, b, = bg.pixel_rgba8(x, y)
          b > 200 && r < 50 && g < 80
        end
      end
      body_quote_mark_pixels = (145..190).sum do |y|
        (125..200).count do |x|
          r, g, b, = bg.pixel_rgba8(x, y)
          b > 200 && r < 50 && g < 80
        end
      end
      expect(title_bar_accent_pixels).to eq(0)
      expect(body_quote_mark_pixels).to be > 1_000
      described_class.social_image_add_profile_image(bg, avatar, mask)
      described_class.social_image_add_byline(bg, name, meta)

      png_bytes = bg.to_png
      expect(png_bytes.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
      decoded = described_class.social_image_decode(png_bytes)
      expect([decoded.width, decoded.height]).to eq([1200, 627])

      profile_bg = described_class.social_image_draw_background("#0f766e", blobs)
      described_class.social_image_draw_profile_window(profile_bg, "#0f766e")
      handle = described_class.social_image_render_text("label", "@janedoe", medium_font, 22, "#525252")
      follow = described_class.social_image_render_text("label", "Follow", bold_font, 21, "white")
      bio = described_class.social_image_render_text(
        "caption", "Distributed systems & Rust.", medium_font, 30, "black", width: 878
      )
      described_class.social_image_add_logo(profile_bg, logo)
      described_class.social_image_add_profile_header(profile_bg, name, handle, follow)
      described_class.social_image_add_profile_bio(profile_bg, bio)
      described_class.social_image_add_profile_card_avatar(profile_bg, avatar, mask)
      described_class.social_image_add_profile_meta(profile_bg, meta)

      Tempfile.create(["social_card", ".png"]) do |tmp|
        profile_bg.write(tmp.path)
        expect(File.size(tmp.path)).to be > 10_000
      end
    ensure
      [bg, decoded, profile_bg, logo, avatar, mask, quote, name, meta, handle, follow, bio].each do |img|
        img&.destroy!
      end
    end
  end

  describe ".render_comment_tree" do
    let(:view) do
      controller = ArticlesController.new
      controller.request = ActionDispatch::TestRequest.create
      controller.response = ActionDispatch::TestResponse.new
      ctx = controller.view_context
      ctx.define_singleton_method(:user_signed_in?) { false }
      ctx
    end

    let(:organization) { create(:organization, name: "Forem & <Org>") }
    let(:author_a) { create(:user, name: "Alice \"OP\" & Co") }
    let(:author_b) { create(:user, name: "Bob <Dev> O'Connor") }
    let(:article) { create(:article, user: author_a, organization: organization, tags: "ruby, rust") }

    before do
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("fixed")
    end

    it "matches CommentsHelper#legacy_nested_comments across 1,000 randomized comment trees" do
      author_a.setting.update_columns(brand_color1: "#234567", display_email_on_profile: true)
      Profile.find_or_create_by!(user: author_a).update_columns(
        summary: "Building native extensions & tools " * 8,
        location: "New York, NY",
      )
      author_a.reload

      author_b.setting.update_columns(brand_color1: "", display_email_on_profile: false)
      Profile.find_or_create_by!(user: author_b).update_columns(
        summary: "Short bio <script>",
        location: "",
      )
      create(:organization_membership, user: author_b, organization: organization, type_of_user: "member")
      author_b.add_role(:base_subscriber)
      author_b.reload

      pool = [
        create(
          :comment,
          user: author_a,
          commentable: article,
          body_markdown: "Root A with [link](https://example.com) & code",
          score: 25,
          public_reactions_count: 4,
          ai_disclosure_level: :some_ai,
        ),
        create(
          :comment,
          user: author_b,
          commentable: article,
          body_markdown: "Comment B edited",
          score: 3,
          public_reactions_count: 1,
          edited_at: 2.hours.ago,
          favorited_by_user_id: author_a.id,
          ai_disclosure_level: :fully_autonomous,
        ),
        create(
          :comment,
          user: author_b,
          commentable: article,
          body_markdown: "Low quality comment",
          score: -120,
          public_reactions_count: 0,
          created_at: 2.years.ago,
        ),
        create(
          :comment,
          user: author_a,
          commentable: article,
          body_markdown: "Hidden comment",
          hidden_by_commentable_user: true,
          score: 0,
        ),
        create(
          :comment,
          user: author_b,
          commentable: article,
          body_markdown: "Deleted comment",
          deleted: true,
        ),
        create(
          :comment,
          user: author_b,
          commentable: article,
          body_markdown: "Super low quality <a href='http://spam.test'>spam</a>",
          score: -100,
        ),
      ]

      # Check the lazy lookup once, then use the same preload as Comments::Tree for every draw.
      expect do
        ActiveRecord::Associations::Preloader.new(
          records: [author_a, author_b], associations: :organization_memberships,
        ).call
      end.not_to change { pool.map { |comment| view.commenter_organization_membership(comment, article) } }

      rng = Random.new(202_611)
      ancestry_for = lambda do |ancestors|
        ancestors.empty? ? nil : ancestors.map(&:id).join("/")
      end

      1_000.times do |iter|
        chosen = pool.sample(rng.rand(1..5), random: rng)
        tree = {}
        # Build a random tree structure and sync each comment's in-memory `ancestry`
        cursor_hashes = [[tree, []]]
        chosen.each do |comment|
          parent_map, ancestors = cursor_hashes.sample(random: rng)
          comment.ancestry = ancestry_for.call(ancestors)
          child_map = {}
          parent_map[comment] = child_map
          cursor_hashes << [child_map, ancestors + [comment]] if ancestors.length < 4
        end

        is_admin = rng.rand(2).zero?
        is_view_root = rng.rand(2).zero?
        discussion_lock = rng.rand(2).zero?
        start_idx = [nil, 0, 5, 7].sample(random: rng)
        start_bb = rng.rand(2).zero?

        view.instance_variable_set(:@article, article)
        view.instance_variable_set(:@discussion_lock, discussion_lock)
        view.instance_variable_set(:@root_comment, nil)

        view.instance_variable_set(:@current_comment_index, start_idx)
        view.instance_variable_set(:@shown_billboard, start_bb)
        native_html = view.__send__(
          :native_nested_comments,
          tree: tree,
          commentable: article,
          is_view_root: is_view_root,
          is_admin: is_admin,
        )
        native_idx = view.instance_variable_get(:@current_comment_index)
        native_bb = view.instance_variable_get(:@shown_billboard)

        view.instance_variable_set(:@current_comment_index, start_idx)
        view.instance_variable_set(:@shown_billboard, start_bb)
        legacy_html = view.__send__(
          :legacy_nested_comments,
          tree: tree,
          commentable: article,
          is_view_root: is_view_root,
          is_admin: is_admin,
        )
        legacy_idx = view.instance_variable_get(:@current_comment_index)
        legacy_bb = view.instance_variable_get(:@shown_billboard)

        expect(native_html).not_to be_nil, "iteration #{iter} returned nil"
        expect(native_html).to eq(legacy_html), "iteration #{iter} HTML mismatch"
        expect(native_idx).to eq(legacy_idx), "iteration #{iter} @current_comment_index mismatch"
        expect(native_bb).to eq(legacy_bb), "iteration #{iter} @shown_billboard mismatch"
      end
    end

    it "returns nil for malformed flat buffers so Ruby falls back safely" do
      static_ctx = view.__send__(:comment_tree_static_context)
      expect(static_ctx).to be_an(Array)
      expect(described_class.render_comment_tree(static_ctx, [], [], [], 0)).to be_nil
    end
  end

  describe ".render_tag_link" do
    let(:view) do
      controller = StoriesController.new
      controller.request = ActionDispatch::TestRequest.create
      controller.response = ActionDispatch::TestResponse.new
      controller.view_context
    end

    it "matches ApplicationHelper#legacy_render_tag_link byte-for-byte across 1,000 randomized inputs" do
      rng = Random.new(202_611_11)
      alphabet = (
        ("a".."z").to_a + ("0".."9").to_a +
        ["-", "_", ".", "~", "!", "$", "&", "'", "(", ")", "*", "+", ",", ";", "=", ":", "@",
         " ", "\"", "<", ">", "#", "?", "%", "é", "日", "🚀"]
      ).freeze
      hex_digits = "0123456789abcdef"

      1_000.times do |iter|
        len = rng.rand(1..18)
        raw_route = Array.new(len) { alphabet.sample(random: rng) }.join
        raw_label = rng.rand(3).zero? ? "#{raw_route} <Tag & 'Label'>" : raw_route
        bg_hex = "##{Array.new(6) { hex_digits[rng.rand(16)] }.join}"
        bg_hex = bg_hex.upcase if rng.rand(4).zero?
        filled = rng.rand(2).zero?
        monochrome = rng.rand(2).zero?
        classes = ["", "mr-1", "custom-tag & \"quoted\""].sample(random: rng)
        path_suffix = [nil, "", "/edit", "?sort=top&dir='asc'"].sample(random: rng)

        tag_obj = Tag.new(name: raw_route, bg_color_hex: bg_hex, text_color_hex: "#ffffff")
        allow(tag_obj).to receive(:accessible_name).and_return(raw_label) if raw_label != raw_route

        native_html = view.__send__(
          :native_render_tag_link,
          tag_obj,
          filled: filled,
          monochrome: monochrome,
          classes: classes,
          path_suffix: path_suffix,
        )
        legacy_html = view.__send__(
          :legacy_render_tag_link,
          tag_obj,
          filled: filled,
          monochrome: monochrome,
          classes: classes,
          path_suffix: path_suffix,
        )

        expect(native_html).not_to be_nil, "iteration #{iter} returned nil for route=#{raw_route.inspect}"
        expect(native_html).to eq(legacy_html), "iteration #{iter} mismatch for route=#{raw_route.inspect}"
      end
    end

    it "declines SafeBuffer, empty/slash routes, 3-digit hexes, and sub-URI script_name cleanly",
       :aggregate_failures do
      expect(described_class.render_tag_link("ruby".html_safe, "ruby", "#3b49df")).to be_nil
      expect(described_class.render_tag_link("ruby", "", "#3b49df")).to be_nil
      expect(described_class.render_tag_link("ruby", "a/b", "#3b49df")).to be_nil
      expect(described_class.render_tag_link("ruby", "ruby", "#fff")).to be_nil

      tag = create(:tag, name: "rustlang", bg_color_hex: "#dea584", text_color_hex: "#000000")
      sub_controller = StoriesController.new
      sub_controller.request = ActionDispatch::TestRequest.create
      sub_controller.response = ActionDispatch::TestResponse.new
      sub_controller.default_url_options = { script_name: "/subpath" }
      sub_view = sub_controller.view_context
      expect(sub_view.__send__(:native_render_tag_link, tag)).to be_nil
      expect(sub_view.render_tag_link(tag)).to eq(sub_view.__send__(:legacy_render_tag_link, tag))
      expect(sub_view.render_tag_link(tag)).to include('href="/subpath/t/rustlang"')

      # Verify mounted route isolation across two distinct mounts in the same process through
      # `ForemSsrHelper#render_native_article_show` (tag links, comment form action, pin path,
      # and response-template settings link).
      author = create(:user)
      article = create(:article, user: author, tags: "rustlang", published: true)
      %w[/subpath-a /subpath-b].each do |mount_prefix|
        mounted_controller = StoriesController.new
        mounted_req = ActionDispatch::TestRequest.create
        mounted_req.script_name = mount_prefix
        mounted_controller.request = mounted_req
        mounted_controller.response = ActionDispatch::TestResponse.new
        mounted_controller.default_url_options = { script_name: mount_prefix }
        mounted_view = mounted_controller.view_context
        mounted_view.define_singleton_method(:user_signed_in?) { true }
        mounted_view.define_singleton_method(:internal_navigation?) { false }
        mounted_view.define_singleton_method(:any_hidden_negative_comments?) { |_a| false }
        mounted_view.define_singleton_method(:has_vid?) { |_a| false }
        mounted_view.define_singleton_method(:comment_cue_enabled?) { |_a| false }
        mounted_view.instance_variable_set(:@article, article.decorate)
        mounted_view.instance_variable_set(:@user, author)
        mounted_view.instance_variable_set(:@user_is_spam, false)
        mounted_view.instance_variable_set(:@organization, nil)
        mounted_view.instance_variable_set(:@comments_count, 0)
        mounted_view.instance_variable_set(:@comments_order, "top")
        mounted_view.instance_variable_set(:@comment, Comment.new)
        mounted_view.instance_variable_set(:@comments_to_show_count, 10)
        mounted_view.instance_variable_set(:@article_json_ld, {})

        html = mounted_view.render_native_article_show(
          body_notices: [],
          discussion_notices: [],
          comment_trees_html: "",
          sticky_nav_articles_html: "",
          bottom_content_mode: 0,
          bottom_content_html: "",
          moderation_modals_html: "",
          hide_comments_modal_html: "",
        ).to_s

        expect(html).to include("href=\"#{mount_prefix}/t/rustlang\"")
        expect(html).to include("action=\"#{mount_prefix}/comments\"")
        expect(html).to include("data-pin-path=\"#{mount_prefix}/stories/feed/pinned_article\"")
        expect(html).to include("href=\"#{mount_prefix}/settings/response-templates\"")
      end
    end
  end

  describe ".render_story_cards" do
    let(:view) do
      controller = StoriesController.new
      controller.request = ActionDispatch::TestRequest.create
      controller.response = ActionDispatch::TestResponse.new
      ctx = controller.view_context
      ctx.define_singleton_method(:user_signed_in?) { false }
      ctx.define_singleton_method(:feed_style_preference) { "basic" }
      ctx
    end

    let(:organization) { create(:organization, name: "Forem & <Org>") }
    let(:author_a) { create(:user, name: "Alice \"Rust\" & O'Connor") }
    let(:author_b) { create(:user, name: "Bob <Systems> Dev") }
    let(:curator) { create(:user, name: "Curator Jane") }

    before do
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("fixed")
      allow(FeatureFlag).to receive(:enabled?).and_call_original
      allow(FeatureFlag).to receive(:enabled?).with(:community_favorites).and_return(true)
      allow(FeatureFlag).to receive(:enabled?).with("subscriber_icon").and_return(true)
      RequestStore.store.clear
    end

    it "matches StoryCardHelper#legacy_render_story_cards byte-for-byte across 1,000 randomized feeds" do
      author_a.add_role(:base_subscriber)
      author_b.add_role(:admin)
      unless Tag.exists?(name: "discuss")
        create(:tag, name: "discuss", bg_color_hex: "#1ad643", text_color_hex: "#ffffff")
      end
      create(:tag, name: "rust", bg_color_hex: "#dea584", text_color_hex: "#000000") unless Tag.exists?(name: "rust")
      create(:tag, name: "ruby", bg_color_hex: "#cc342d", text_color_hex: "#ffffff") unless Tag.exists?(name: "ruby")
      stub_const("FlareTag::FLARE_TAG_IDS_HASH", Tag.where(name: %w[discuss]).pluck(:name, :id).to_h.freeze)

      rich_article = create(
        :article,
        user: author_a,
        organization: organization,
        title: "Rewriting <Hot> Story Cards & \"Tag Pills\" in 'Rust'",
        tags: "discuss, rust, ruby",
        main_image: "https://s3.amazonaws.com/bucket/cover-image.png",
        main_image_height: 420,
        main_image_background_hex_color: "#223344",
      )
      create(:context_note, article: rich_article, body_markdown: "Helpful **community** note & context")
      create(:reaction, reactable: rich_article, user: author_b, category: "like")
      create(:reaction, reactable: rich_article, user: curator, category: "unicorn")
      rich_article.update_columns(
        public_reactions_count: 2,
        comments_count: 5,
        reading_time: 6,
        favorited_by_user_id: curator.id,
      )
      rich_article.reload

      long_status_title = (1..10).map do |n|
        "Line #{n} <tag> & https://www.example.com/very/long/status/path/#{n}"
      end.join("\n")
      status_article = create(:article, user: author_b)
      status_article.update_columns(
        type_of: "status",
        title: long_status_title,
        body_markdown: nil,
        processed_html: "<p>Status preview with <img src=\"https://media.dev.to/pic.png\" /> &amp; details</p>",
        comments_count: 0,
        reading_time: 0,
        favorited_by_user_id: author_a.id,
      )
      status_article.reload

      embed_video_article = create(
        :article,
        user: author_a,
        title: "YouTube Embed & Stream",
        tags: "ruby",
      )
      embed_video_article.update_columns(
        video: "https://www.youtube.com/embed/dQw4w9WgXcQ",
        comments_count: 1,
        public_reactions_count: 1,
      )
      create(:reaction, reactable: embed_video_article, user: author_b, category: "like")
      embed_video_article.reload

      native_video_article = create(
        :article,
        user: author_b,
        organization: organization,
        title: "Native Video Upload 'Demo'",
        tags: "rust",
      )
      native_video_article.update_columns(
        video: "https://dw71fyauz7yz9.cloudfront.net/video-upload/demo.m3u8",
        video_thumbnail_url: "https://s3.amazonaws.com/bucket/video-thumb.jpg",
        video_duration_in_seconds: 3725,
        comments_count: 2,
        published_at: 2.years.ago,
        crossposted_at: 1.year.ago,
      )
      native_video_article.reload
      native_video_article.favorited_by_user_id = 999_999_999

      minimal_projection_article = Article
        .minimal_feed_column_select
        .find(rich_article.id)

      pool = [
        rich_article,
        rich_article.decorate,
        status_article,
        embed_video_article,
        native_video_article.decorate,
        minimal_projection_article,
      ]

      # Match StoriesController's ordering so both renderers see the same first note as a lazy lookup.
      expect do
        ActiveRecord::Associations::Preloader.new(
          records: pool.map { |story| story.decorated? ? story.object : story },
          associations: :context_notes,
          scope: ContextNote.order(:id),
        ).call
      end.not_to change { pool.map { |story| story.context_notes.first&.processed_html } }

      discuss_tag_record = Tag.find_by!(name: "discuss")
      locales = %i[en fr pt]
      rng = Random.new(202_611_12)

      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return("media.dev.to")
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return("media2.dev.to")

      1_000.times do |iter|
        chosen_locale = locales.sample(random: rng)
        I18n.with_locale(chosen_locale) do
          batch = pool.sample(rng.rand(1..5), random: rng)

          signed_in = rng.rand(2).zero?
          viewer = [author_a, curator, nil].sample(random: rng)
          signed_in = false if viewer.nil?
          feed_pref = %w[basic rich].sample(random: rng)
          curation_view = rng.rand(3).zero?
          is_home_feed = rng.rand(2).zero?
          featured = rng.rand(3).zero?
          pinned = rng.rand(4).zero?
          org_index = rng.rand(3).zero?
          tag_ivar = [nil, "discuss", discuss_tag_record].sample(random: rng)

          RequestStore.store[:user_signed_in] = signed_in
          view.define_singleton_method(:user_signed_in?) { signed_in }
          view.define_singleton_method(:current_user) { signed_in ? viewer : nil }
          view.define_singleton_method(:feed_style_preference) { feed_pref }
          view.instance_variable_set(:@user, signed_in ? viewer : nil)
          view.instance_variable_set(:@organization_article_index, org_index)
          view.instance_variable_set(:@tag, tag_ivar)

          opts = {
            featured: featured,
            pinned: pinned,
            curation_view: curation_view,
            is_home_feed: is_home_feed
          }
          opts[:show_organization] = rng.rand(2).zero? if rng.rand(3).zero?
          if !featured && rng.rand(4).zero?
            opts[:featured_for] = ->(s) { s.main_image.present? }
          end

          native_html = view.__send__(:native_render_story_cards, batch, **opts)
          legacy_html = view.__send__(:legacy_render_story_cards, batch, **opts)

          expect(native_html).not_to be_nil, "iteration #{iter} (locale=#{chosen_locale}) returned nil"
          expect(native_html).to eq(legacy_html), "iteration #{iter} (locale=#{chosen_locale}) HTML mismatch"
        end
      end
    end

    it "returns nil for malformed flat buffers and falls back cleanly for non-Article doubles" do
      static_ctx = view.__send__(:story_card_static_context)
      expect(static_ctx).to be_an(Array)
      expect(described_class.render_story_cards(static_ctx, [], [], [], [])).to be_nil
      expect(view.__send__(:native_render_story_cards, ["not-an-article"])).to be_nil
    end
  end

  describe "Pure-Rust Image Manipulation & Avatar Rendering (MiniMagick Replacement)" do
    let(:fixture_jpg_path) { Rails.root.join("spec/fixtures/files/800x600.jpg").to_s }
    let(:fixture_png_path) { Rails.root.join("spec/fixtures/files/800x600.png").to_s }
    let(:fixture_webp_path) { Rails.root.join("spec/fixtures/files/800x600.webp").to_s }
    let(:fixture_gif_path) { Rails.root.join("spec/fixtures/files/high_frame_count.gif").to_s }
    let(:fixture_gps_jpg_path) { Rails.root.join("spec/fixtures/files/image_gps_data.jpg").to_s }
    let(:fixture_svg_path) { Rails.root.join("spec/fixtures/files/300x100.svg").to_s }
    let(:fixture_gradient_svg_path) { Rails.root.join("spec/fixtures/files/unicorn.svg").to_s }
    let(:default_svg_font_path) { BaseUploader::DEFAULT_SVG_FONT_PATH }

    # Pure-Ruby 8-bit RGB/RGBA PNG scanline decoder (`Zlib::Inflate` + RFC 2083 filter reconstruction)
    # used as an independent pixel-level verification oracle in specs without external gems/CLIs.
    let(:pure_ruby_png_pixels) do
      lambda do |png_bytes|
        pos = 8
        width = height = channels = nil
        idat = +"".b
        while pos + 8 <= png_bytes.bytesize
          len, type = png_bytes.byteslice(pos, 8).unpack("Na4")
          chunk = png_bytes.byteslice(pos + 8, len)
          case type
          when "IHDR"
            width, height, bit_depth, color_type = chunk.unpack("NNC2")
            raise "unsupported bit depth #{bit_depth}" unless bit_depth == 8

            channels = color_type == 6 ? 4 : 3
          when "IDAT"
            idat << chunk
          when "IEND"
            break
          end
          pos += 12 + len
        end
        raw = Zlib::Inflate.inflate(idat)
        stride = width * channels
        prev = Array.new(stride, 0)
        rows = Array.new(height)
        offset = 0
        height.times do |y|
          filter = raw.getbyte(offset)
          offset += 1
          cur = raw.byteslice(offset, stride).bytes
          offset += stride
          case filter
          when 1 # Sub
            (channels...stride).each { |i| cur[i] = (cur[i] + cur[i - channels]) & 0xFF }
          when 2 # Up
            stride.times { |i| cur[i] = (cur[i] + prev[i]) & 0xFF }
          when 3 # Average
            stride.times do |i|
              left = i >= channels ? cur[i - channels] : 0
              cur[i] = (cur[i] + ((left + prev[i]) >> 1)) & 0xFF
            end
          when 4 # Paeth
            stride.times do |i|
              a = i >= channels ? cur[i - channels] : 0
              b = prev[i]
              c = i >= channels ? prev[i - channels] : 0
              p = a + b - c
              pa = (p - a).abs
              pb = (p - b).abs
              pc = (p - c).abs
              pr = if pa <= pb && pa <= pc
                     a
                   else
                     (pb <= pc ? b : c)
                   end
              cur[i] = (cur[i] + pr) & 0xFF
            end
          end
          rows[y] = cur
          prev = cur
        end
        [width, height, channels, rows]
      end
    end

    describe ".render_profile_image_png (Images::ProfileImageGenerator)" do
      it "renders deterministic 400x400 8-bit RGB PNGs verified by pure-Ruby pixel oracle across 1,000 combinations",
         :aggregate_failures do
        rng = Random.new(20_261_111)
        parse_hex_rgb = ->(hex) { [hex[1..2].to_i(16), hex[3..4].to_i(16), hex[5..6].to_i(16)] }

        combinations = Array.new(1_000) do
          palette = Images::ProfileImageGenerator::PALETTES.sample(random: rng)
          traits = {
            palette: rng.rand(2).zero? ? palette : palette.transform_keys(&:to_s),
            backdrop: Images::ProfileImageGenerator::BACKDROP_STYLES.sample(random: rng),
            outfit: Images::ProfileImageGenerator::OUTFIT_STYLES.sample(random: rng),
            arm: Images::ProfileImageGenerator::ARM_STYLES.sample(random: rng),
            head: Images::ProfileImageGenerator::HEAD_STYLES.sample(random: rng),
            topper: Images::ProfileImageGenerator::TOPPER_STYLES.sample(random: rng),
            eyes: Images::ProfileImageGenerator::EYE_STYLES.sample(random: rng),
            accessory: Images::ProfileImageGenerator::ACCESSORY_STYLES.sample(random: rng),
            cheeks: Images::ProfileImageGenerator::CHEEK_STYLES.sample(random: rng),
            mouth: Images::ProfileImageGenerator::MOUTH_STYLES.sample(random: rng)
          }
          traits = traits.transform_keys(&:to_s) if rng.rand(3).zero?
          [palette, traits]
        end

        # The native renderer releases the GVL, so the 1,000 renders run on four threads while every
        # assertion stays on the main thread. The sequential re-render below then also proves that
        # renders made concurrently are byte-identical to sequential ones.
        pngs = combinations.each_slice(250).map do |slice|
          Thread.new { slice.map { |(_palette, traits)| described_class.render_profile_image_png(traits) } }
        end.flat_map(&:value)
        expect(pngs.size).to eq(1_000)

        combinations.zip(pngs).each_with_index do |((palette, traits), png), iteration|
          expect(png.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b), "iteration #{iteration} invalid PNG magic"
          # Width=400, Height=400, BitDepth=8, ColorType=2 (RGB), non-blank compressed payload
          expect(png.byteslice(16, 10).unpack("NNC2")).to eq([400, 400, 8, 2]),
                                                          "iteration #{iteration} invalid IHDR"
          expect(png.bytesize).to be > 1_500, "iteration #{iteration} suspiciously blank PNG"

          next unless (iteration % 40).zero?

          expect(described_class.render_profile_image_png(traits)).to eq(png)

          w, h, ch, rows = pure_ruby_png_pixels.call(png)
          expect([w, h, ch]).to eq([400, 400, 3])
          bg_rgb = parse_hex_rgb.call(palette[:bg])
          body_rgb = parse_hex_rgb.call(palette[:body])
          shirt_rgb = parse_hex_rgb.call(palette[:shirt])
          pixel_at = ->(x, y) { rows[y][x * ch, 3] }

          # Outer corner (2, 2) sits outside backdrop decorations and matches palette[:bg]
          expect(pixel_at.call(2, 2)).to eq(bg_rgb), "iteration #{iteration} corner bg mismatch"
          # Lower chin/bezel (200, 248) sits inside every head style's body fill (`palette[:body]`)
          expect(pixel_at.call(200, 248)).to eq(body_rgb), "iteration #{iteration} head body color mismatch"
          # Lower torso (165, 355) renders outfit/body foreground distinct from background
          expect(pixel_at.call(165, 355)).not_to eq(bg_rgb), "iteration #{iteration} blank torso"
          expect(body_rgb == bg_rgb && shirt_rgb == bg_rgb).to be(false)
        end
      end

      it "validates trait hash inputs and unknown trait variants", :aggregate_failures do
        expect { described_class.render_profile_image_png(nil) }.to raise_error(ArgumentError)
        expect { described_class.render_profile_image_png({ palette: nil }) }.to raise_error(ArgumentError)

        invalid_traits = Images::ProfileImageGenerator.__send__(:select_traits, Random.new(1))
          .merge(mouth: :unknown_mouth)
        expect { described_class.render_profile_image_png(invalid_traits) }.to raise_error(ArgumentError)
      end
    end

    describe ".image_inspect, .image_inspect_file, and .image_frame_count" do
      it "matches FastImage dimensions and format across real repository fixtures", :aggregate_failures do
        [
          [fixture_jpg_path, "jpeg", 1],
          [fixture_png_path, "png", 1],
          [fixture_webp_path, "webp", 1],
          [fixture_svg_path, "svg", 1],
          [fixture_gps_jpg_path, "jpeg", 1],
        ].each do |path, expected_format, expected_frames|
          info = described_class.image_inspect_file(path)
          expect(info[:format]).to eq(expected_format)
          expect([info[:width], info[:height]]).to eq(FastImage.size(path))
          expect(info[:frame_count]).to eq(expected_frames)
        end

        gif_info = described_class.image_inspect_file(fixture_gif_path)
        expect(gif_info[:format]).to eq("gif")
        expect([gif_info[:width], gif_info[:height]]).to eq(FastImage.size(fixture_gif_path))
        expect(gif_info[:frame_count]).to be > 20
        expect(described_class.image_frame_count(fixture_gif_path)).to eq(gif_info[:frame_count])
      end

      it "matches FastImage across 1,000 randomized PNG, GIF, BMP, and SVG headers", :aggregate_failures do
        rng = Random.new(99_887_766)

        1_000.times do |iteration|
          w = rng.rand(1..4096)
          h = rng.rand(1..4096)

          case iteration % 4
          when 0
            ihdr = [w, h, 8, 6, 0, 0, 0].pack("NNC5")
            crc = [Zlib.crc32("IHDR".b + ihdr)].pack("N")
            bytes = "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + ihdr + crc +
              [0].pack("N") + "IEND".b + [Zlib.crc32("IEND".b)].pack("N")
            expected_fmt = "png"
            expected_frames = 1
          when 1
            frames = rng.rand(1..12)
            # Minimal GIF89a header + N minimal image descriptors (',' + 9 header bytes + LZW min=2 + 0x00)
            frame_block = [",".b, [0, 0, 1, 1, 0].pack("v4C"), "\x02\x00".b].join * frames
            bytes = "GIF89a".b + [w, h, 0x80, 0, 0].pack("vvCCC") + ("\x00" * 6).b + frame_block + ";".b
            expected_fmt = "gif"
            expected_frames = frames
          when 2
            # Minimal 24-bit BMP header (BITMAPINFOHEADER = 40 bytes)
            file_header = "BM".b + [54, 0, 0, 54].pack("VvvV")
            dib_header = [40, w, h, 1, 24, 0, 0, 0, 0, 0, 0].pack("Vl<l<vvVVl<l<VV")
            bytes = file_header + dib_header
            expected_fmt = "bmp"
            expected_frames = 1
          when 3
            bytes = %(<svg xmlns="http://www.w3.org/2000/svg" width="#{w}" height="#{h}"></svg>).b
            expected_fmt = "svg"
            expected_frames = 1
          end

          info = described_class.image_inspect(bytes)
          expect(info[:format]).to eq(expected_fmt), "iteration #{iteration}"
          expect([info[:width], info[:height]]).to eq([w, h]), "iteration #{iteration}"
          expect(info[:frame_count]).to eq(expected_frames), "iteration #{iteration}"
          expect(FastImage.size(StringIO.new(bytes))).to eq([w, h]), "iteration #{iteration} FastImage parity"
        end
      end

      it "raises ArgumentError on empty, truncated, or unrecognized binary inputs", :aggregate_failures do
        ["", "not an image", "\x89PNG\r\n\x1A\n\x00\x00", "\xFF\xD8\xFF", "RIFF\x04\x00\x00\x00WEBP"].each do |bad|
          expect { described_class.image_inspect(bad.b) }.to raise_error(ArgumentError)
        end
      end
    end

    describe ".image_strip_and_auto_orient" do
      it "handles all 8 EXIF orientations (lossless strip on 1, pixel orientation + dimension swap on 2..8)",
         :aggregate_failures do
        raw_jpg = File.binread(fixture_jpg_path)

        (1..8).each do |orientation|
          exif_app1 =
            "\xFF\xE1\x00\x22Exif\x00\x00MM\x00\x2A\x00\x00\x00\x08" \
            "\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01".b +
            [orientation].pack("n") + "\x00\x00\x00\x00\x00\x00".b
          tagged = "\xFF\xD8".b + exif_app1 + raw_jpg.byteslice(2..)

          expect(described_class.image_inspect(tagged)[:exif_orientation]).to eq(orientation)

          stripped = described_class.image_strip_and_auto_orient(tagged)
          expect(stripped).not_to be_nil

          info = described_class.image_inspect(stripped)
          expect(info[:exif_orientation]).to eq(1), "orientation #{orientation} not reset"
          expected_dims = orientation >= 5 ? [600, 800] : [800, 600]
          expect([info[:width], info[:height]]).to eq(expected_dims), "orientation #{orientation} dims mismatch"
          expect(EXIFR::JPEG.new(StringIO.new(stripped)).exif?).to be(false)
        end
      end
    end

    describe ".image_resize_to_fill, .image_resize_to_limit, and .image_convert_to_png" do
      let(:legacy_resize_to_limit_dims) do
        lambda do |src_w, src_h, max_w, max_h|
          return [src_w, src_h] if max_w.nil? && max_h.nil?

          scale_w = max_w ? max_w.to_f / src_w : Float::INFINITY
          scale_h = max_h ? max_h.to_f / src_h : Float::INFINITY
          scale = [scale_w, scale_h].min
          return [src_w, src_h] if scale >= 1.0

          [(src_w * scale).round.clamp(1, src_w), (src_h * scale).round.clamp(1, src_h)]
        end
      end

      it "matches CarrierWave/MiniMagick dimension math across 1,000 randomized resize operations",
         :aggregate_failures do
        rng = Random.new(424_242)
        gravities = %w[Center North South East West NorthWest NorthEast SouthWest SouthEast]

        # Build a compact pool of distinct synthetic RGB/RGBA PNGs of varied aspect ratios
        sample_sources = [[48, 32], [32, 48], [64, 64], [90, 30], [25, 75], [120, 80]].map do |sw, sh|
          svg = %(<svg xmlns="http://www.w3.org/2000/svg" width="#{sw}" height="#{sh}">) +
            %(<rect width="#{sw}" height="#{sh}" fill="#3b49df"/>) +
            %(<circle cx="#{sw / 2}" cy="#{sh / 2}" r="#{[sw, sh].min / 3}" fill="#ffffff"/></svg>)
          [sw, sh, described_class.image_convert_to_png(svg)]
        end

        1_000.times do |iteration|
          sw, sh, src_png = sample_sources.sample(random: rng)

          if iteration.even?
            tw = rng.rand(4..96)
            th = rng.rand(4..96)
            gravity = gravities.sample(random: rng)
            resized_bytes, fmt = described_class.image_resize_to_fill(src_png, tw, th, gravity)
            info = described_class.image_inspect(resized_bytes)
            expect([fmt, info[:format], info[:width], info[:height]]).to eq(["png", "png", tw, th]),
                                                                         "fill iter #{iteration}"
          else
            max_w = rng.rand(4).zero? ? nil : rng.rand(8..140)
            max_h = max_w.nil? || rng.rand(4) != 0 ? rng.rand(8..140) : nil
            resized_bytes, fmt = described_class.image_resize_to_limit(src_png, max_w, max_h)
            info = described_class.image_inspect(resized_bytes)
            expected_w, expected_h = legacy_resize_to_limit_dims.call(sw, sh, max_w, max_h)
            expect([fmt, info[:format]]).to eq(%w[png png]), "limit fmt iter #{iteration}"
            expect(info[:width]).to be_within(1).of(expected_w), "limit width iter #{iteration}"
            expect(info[:height]).to be_within(1).of(expected_h), "limit height iter #{iteration}"
            expect(info[:width]).to be <= max_w if max_w
            expect(info[:height]).to be <= max_h if max_h
          end
        end
      end

      it "converts text and gradient SVGs and composites Subforem social images in-process",
         :aggregate_failures do
        svg_png = described_class.image_convert_to_png(
          File.binread(fixture_svg_path),
          font_path: default_svg_font_path,
        )
        expect(described_class.image_inspect(svg_png)).to include(format: "png", width: 300, height: 100)

        gradient_png = described_class.image_convert_to_png(
          File.binread(fixture_gradient_svg_path),
          font_path: default_svg_font_path,
        )
        expect(described_class.image_inspect(gradient_png)[:format]).to eq("png")

        logo_bytes = File.binread(fixture_png_path)
        template_bytes = Rails.root.join("app/assets/images/social_template.png").binread
        social_png = described_class.subforem_social_image_png(
          logo_bytes,
          template_bytes,
          custom_background: true,
        )
        expect(described_class.image_inspect(social_png)).to include(format: "png", width: 1000, height: 500)
      end

      it "handles extreme aspect ratios, <defs>/<symbol>/<use>/<style> SVGs, and multi-threaded GVL execution",
         :aggregate_failures do
        # 1. Extreme 4096x1 banner -> 1000x500 without multi-GB intermediate allocation
        banner_svg = '<svg xmlns="http://www.w3.org/2000/svg" width="4096" height="1">' \
                     '<rect width="4096" height="1" fill="#16a34a"/></svg>'
        banner_png = described_class.image_convert_to_png(banner_svg)
        filled_png, fmt = described_class.image_resize_to_fill(banner_png, 1000, 500, "Center")
        expect([fmt, described_class.image_inspect(filled_png)]).to eq(
          ["png", { format: "png", width: 1000, height: 500, frame_count: 1, exif_orientation: 1 }],
        )

        # 2. SVG with <style>, <defs>, <symbol>, and <use href> + reject_blank verification
        symbol_svg = <<~SVG
          <svg xmlns="http://www.w3.org/2000/svg" width="48" height="24" viewBox="0 0 48 24">
            <style>.mark { fill: #e11d48; }</style>
            <defs><symbol id="badge" viewBox="0 0 12 12"><rect width="12" height="12" class="mark"/></symbol></defs>
            <use href="#badge" x="12" y="0" width="24" height="24"/>
          </svg>
        SVG
        rendered_png = described_class.image_convert_to_png(symbol_svg, reject_blank: true)
        w, h, ch, rows = pure_ruby_png_pixels.call(rendered_png)
        expect([w, h, ch]).to eq([48, 24, 4])
        expect(rows[12][24 * 4, 4]).to eq([0xE1, 0x1D, 0x48, 0xFF])

        empty_svg = '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"></svg>'
        expect { described_class.image_convert_to_png(empty_svg, reject_blank: true) }.to raise_error(ArgumentError)

        # 3. Concurrent Ruby threads executing GVL-released native image operations in parallel
        jpg_bytes = File.binread(fixture_jpg_path)
        results = Array.new(8) do |idx|
          Thread.new do
            out, out_fmt = described_class.image_resize_to_fill(jpg_bytes, 64 + idx, 64 + idx, "Center")
            [out_fmt, described_class.image_inspect(out)[:width]]
          end
        end.map(&:value)
        expect(results).to eq((0...8).map { |idx| ["jpeg", 64 + idx] })
      end

      it "verifies exported symbols on disk before requiring candidate binaries" do
        Tempfile.create(["stale_forem_native", ".#{ForemNative::Builder.dlext}"]) do |tmp|
          tmp.binmode
          tmp.write("ELF_WITHOUT_REQUIRED_SYMBOL")
          tmp.flush

          expect(ForemNative::Builder.binary_exports_symbol?(tmp.path, described_class::LATEST_NATIVE_SYMBOL))
            .to be(false)
          expect(ForemNative::Builder.binary_exports_symbol?(tmp.path, :ELF_WITHOUT_REQUIRED_SYMBOL))
            .to be(true)
        end
      end
    end
  end

  describe "Ahoy email link tracking kernels" do
    require "addressable/uri"
    require "base64"
    require "cgi"
    require "nokogiri"
    require "openssl"

    let(:secret_token) { "forem_test_ahoy_secret_token_32bytes" }
    let(:app_domain) { "dev.to" }
    let(:external_base) { "https://dev.to/ahoy/click" }

    let(:legacy_signature) do
      lambda do |secret, token, campaign, url|
        data = [token, campaign, url].map { |v| Base64.strict_encode64(v.to_s) }.join("|")
        Base64.urlsafe_encode64(OpenSSL::HMAC.digest("SHA256", secret, data), padding: false)
      end
    end

    let(:legacy_decorate_url) do
      lambda do |href, domain, token, campaign, secret, ext_base|
        uri = begin
          Addressable::URI.heuristic_parse(href.to_s)
        rescue StandardError
          nil
        end
        next nil unless uri&.absolute? && %w[http https].include?(uri.scheme)
        next nil if href.to_s.match?(/unsubscribe/i)
        next nil if href.to_s.include?("ahoy_click=true")
        next nil if uri.host == domain && uri.path.to_s.start_with?("/ahoy/")

        sig = legacy_signature.call(secret, token, campaign, href)
        if uri.host == domain
          tracking_params = {
            "ahoy_click" => true,
            "t" => token,
            "s" => sig,
            "u" => CGI.escape(href),
            "c" => campaign
          }.reject { |_k, v| v.nil? || v.to_s.empty? }
          uri.query_values = (uri.query_values(Array) || []) + tracking_params.to_a
          port_part = uri.port ? ":#{uri.port}" : ""
          url = "#{uri.scheme}://#{uri.host}#{port_part}#{uri.path}"
          url += "?#{uri.query}" if uri.query && uri.query != ""
          url
        else
          params = []
          params << "c=#{CGI.escape(campaign)}" unless campaign.nil?
          params << "s=#{CGI.escape(sig)}"
          params << "t=#{CGI.escape(token)}"
          params << "u=#{CGI.escape(href)}"
          "#{ext_base}?#{params.join('&')}"
        end
      end
    end

    let(:legacy_decorate_html) do
      lambda do |html, domain, token, campaign, secret, ext_base|
        doc = Nokogiri::HTML::DocumentFragment.parse(html)
        doc.css("a[href]").each do |link|
          if link["data-skip-click"]
            link.remove_attribute("data-skip-click")
            next
          end
          decorated = legacy_decorate_url.call(link["href"], domain, token, campaign, secret, ext_base)
          link["href"] = decorated if decorated
        end
        doc.to_s.gsub("&amp;", "&")
      end
    end

    it "matches AhoyEmail::Utils.signature across edge cases and 1,000 randomized inputs" do
      rng = Random.new(424_242)
      edge_cases = [
        ["short", "tok", "", "https://dev.to/ben/post"],
        ["a" * 100, "token_with_unicode_🚀", "digest-2026", "https://dev.to/search?q=100%25%20ruby&x=café"],
        [secret_token, "", "", ""],
        [secret_token, "abc123", "spring 2026", "https://example.com/a?b=1&c=2#frag"],
      ]
      edge_cases.each do |secret, tok, camp, url|
        expect(described_class.ahoy_signature(secret, tok, camp, url))
          .to eq(legacy_signature.call(secret, tok, camp, url))
      end

      alphabet = ("a".."z").to_a + ("A".."Z").to_a + ("0".."9").to_a + %w[- _ . ~ / ? & = % + : # café 🚀]
      1_000.times do |i|
        secret = Array.new(rng.rand(1..96)) { alphabet.sample(random: rng) }.join
        tok = Array.new(rng.rand(0..40)) { alphabet.sample(random: rng) }.join
        camp = rng.rand(3).zero? ? "" : Array.new(rng.rand(1..24)) { alphabet.sample(random: rng) }.join
        url = "https://dev.to/#{Array.new(rng.rand(0..60)) { alphabet.sample(random: rng) }.join}"
        expect(described_class.ahoy_signature(secret, tok, camp, url))
          .to eq(legacy_signature.call(secret, tok, camp, url)), "iteration #{i}"
      end
    end

    it "matches legacy URL decoration across internal, external, skip, plain-text, and out-of-domain inputs" do
      # Out-of-domain inputs return nil so Ruby falls back cleanly
      [
        "example.com",
        "dev.to/ben/post",
        "  https://dev.to/ben/post  ",
        "https://user:pass@example.com/post",
        "https://dev.to/post?bad=%ZZ",
        "https://dev.to/post?a=1&&b=2",
      ].each do |out_of_domain|
        expect(
          described_class.ahoy_decorate_url(out_of_domain, app_domain, "tok", nil, secret_token, external_base),
        ).to be_nil, "expected nil for #{out_of_domain.inspect}"
      end

      # External URL without external_base_url returns nil (defer to Ruby url_for)
      expect(
        described_class.ahoy_decorate_url("https://example.com/post", app_domain, "tok", nil, secret_token, nil),
      ).to be_nil

      # Guaranteed unchanged/skipped inputs return false (no Ruby fallback needed)
      [
        "",
        "Ben Halpern",
        "A post you might like",
        "A post you might like.",
        "1.5 minutes read",
        "mailto:yo@example.com",
        "javascript:alert(1)",
        "/relative/path.html",
        "#section.1",
        "https://dev.to/email_subscriptions/unsubscribe?ut=xyz",
        "https://dev.to/post?ahoy_click=true&t=old&s=sig&u=x",
        "https://dev.to/ahoy/click?t=old&s=sig&u=https%3A%2F%2Fexample.com",
      ].each do |unchanged|
        expect(
          described_class.ahoy_decorate_url(unchanged, app_domain, "tok", nil, secret_token, external_base),
        ).to be(false), "expected false for #{unchanged.inspect}"
      end

      # 1,000 randomized differential URLs
      rng = Random.new(424_242)
      hosts = ["dev.to", "dev.to:3000", "DEV.TO", "example.com", "github.com", "sub.example.org:8443"]
      paths = ["", "/", "/ben/some-post", "/search", "/ahoy/click", "/email_subscriptions/unsubscribe", "/ben/café"]
      queries = [
        nil,
        "",
        "context=digest",
        "q=100%25%20ruby&sort=top",
        "a+b=hello+world&b=foo%20bar&c+d&bare&empty=",
        "bb=42&tag=ruby&tag=rust",
        "ahoy_click=true&t=old",
      ]
      campaigns = [nil, "", "digest", "weekly digest 2026"]

      # Explicit edge cases: literal `+` in query keys and empty token preserving existing `t`
      [
        ["https://dev.to/search?a+b=one+two&c+d", "tok123", nil],
        ["https://dev.to/post?t=original", "", nil],
      ].each do |href, tok, camp|
        native = described_class.ahoy_decorate_url(href, app_domain, tok, camp, secret_token, external_base)
        expected = legacy_decorate_url.call(href, app_domain, tok, camp, secret_token, external_base)
        expect(native).to eq(expected), "href=#{href.inspect} tok=#{tok.inspect}"
      end

      1_000.times do |i|
        scheme = %w[http https HTTP HTTPS].sample(random: rng)
        host = hosts.sample(random: rng)
        path = paths.sample(random: rng)
        query = queries.sample(random: rng)
        frag = rng.rand(4).zero? ? "#section-#{rng.rand(1..9)}" : ""
        href = "#{scheme}://#{host}#{path}#{query ? "?#{query}" : ''}#{frag}"
        tok = "tok_#{rng.rand(10_000)}_#{['a', 'b c', 'x~y'].sample(random: rng)}"
        camp = campaigns.sample(random: rng)

        native = described_class.ahoy_decorate_url(href, app_domain, tok, camp, secret_token, external_base)
        expected = legacy_decorate_url.call(href, app_domain, tok, camp, secret_token, external_base)
        actual = native == false ? nil : native
        expect(actual).to eq(expected), "iteration #{i}: href=#{href.inspect} camp=#{camp.inspect}"
      end
    end

    it "rewrites HTML fragments identically to the Ruby reference" do
      html_cases = [
        %(<div><a href="https://dev.to/ben/some-post?context=digest">Read</a></div>),
        %(<a href="https://dev.to/sponsor?bb=42">Ad</a>),
        %(<a href="https://dev.to/ben/post" data-skip-click="true">Skip</a>),
        %(<a href="https://dev.to/ben/post" data-skip-click>Skip bool</a>),
        %(<p>Hello &amp; welcome <a href="https://dev.to/ben/post?a=1&amp;b=2">here</a> and <a href="https://example.com/x">there</a></p>),
        %(<article><p>No anchors here</p></article>),
        %(<img alt="Example: <a href='https://dev.to/post'>">),
        %(<a href='https://dev.to/ben/single-quoted'>Read</a>),
      ]

      html_cases.each do |html|
        actual = described_class.ahoy_decorate_html(html, app_domain, "tok123", "digest", secret_token, external_base)
        expected = legacy_decorate_html.call(html, app_domain, "tok123", "digest", secret_token, external_base)
        actual_doc = Nokogiri::HTML::DocumentFragment.parse(actual)
        expected_doc = Nokogiri::HTML::DocumentFragment.parse(expected)
        actual_anchors = actual_doc.css("a[href]").map { |a| a.attributes.transform_values(&:value) }
        expected_anchors = expected_doc.css("a[href]").map { |a| a.attributes.transform_values(&:value) }
        expect(actual_anchors).to eq(expected_anchors), "html=#{html.inspect}"
        expect(actual).not_to include("data-skip-click")
      end

      [
        %(<!-- <a href="https://dev.to/a">A</a> -->),
        %(<textarea><a href="https://dev.to/a">A</a></textarea>),
        %(<a href='https://dev.to/post"title="injected'>Read</a>),
      ].each do |deferred_html|
        expect(
          described_class.ahoy_decorate_html(
            deferred_html,
            app_domain, "tok", nil, secret_token, external_base
          ),
        ).to be_nil, "expected nil for #{deferred_html.inspect}"
      end
    end

    it "rewrites nested Customer.io payloads in a single FFI crossing" do
      payload = {
        "subject" => "Your weekly DEV digest.",
        "name" => "Ben",
        "count" => 42,
        "unsubscribe_url" => "https://dev.to/email_subscriptions/unsubscribe?ut=xyz",
        "articles" => [
          {
            "title" => "1.5 minutes read: Rust in Forem",
            "url" => "https://dev.to/ben/rust-in-forem?context=digest",
            "smart_summary" => %(<p>Check out <a href="https://dev.to/ben/rust-in-forem">this post</a> and <a href="https://example.com/docs">docs</a>.</p>)
          },
        ],
        "billboards_html" => {
          "first" => %(<a href="https://dev.to/sponsor?bb=42">Sponsor</a>)
        }
      }
      result = described_class.ahoy_decorate_payload(payload, app_domain, "tok123", nil, secret_token, external_base)
      expected_sponsor = legacy_decorate_url.call(
        "https://dev.to/sponsor?bb=42", app_domain, "tok123", nil, secret_token, external_base
      )
      expect(result["subject"]).to equal(payload["subject"])
      expect(result["name"]).to equal(payload["name"])
      expect(result["count"]).to eq(42)
      expect(result["unsubscribe_url"]).to equal(payload["unsubscribe_url"])
      expect(result["articles"][0]["url"]).to eq(
        legacy_decorate_url.call(payload["articles"][0]["url"], app_domain, "tok123", nil, secret_token, external_base),
      )
      expect(
        Nokogiri::HTML::DocumentFragment.parse(result["billboards_html"]["first"]).at_css("a")["href"],
      ).to eq(expected_sponsor)
    end

    it "defers identity hashes and stays safe across GC compaction during payload walks" do
      identity_hash = {}.compare_by_identity
      identity_hash[+"url"] = "https://dev.to/ben/first"
      identity_hash[+"url"] = "https://dev.to/ben/second"
      expect(
        described_class.ahoy_decorate_payload(identity_hash, app_domain, "tok123", nil, secret_token, external_base),
      ).to be_nil

      large_payload = {
        "items" => Array.new(64) do |idx|
          { "k#{idx}" => "https://dev.to/ben/post-#{idx}", "ext" => "https://example.com/p/#{idx}" }
        end
      }
      GC.compact if GC.respond_to?(:compact)
      compacted_result = described_class.ahoy_decorate_payload(
        large_payload, app_domain, "tok123", nil, secret_token, external_base
      )
      expect(compacted_result["items"].size).to eq(64)
      expect(compacted_result["items"].last["k63"]).to include("ahoy_click=true")
    end
  end

  describe "FeedEvents ingestion, deduplication & FeedConfig counter scoring kernels" do
    let(:categories) { %w[impression click reaction comment extended_pageview] }
    let(:category_map) { categories.each_with_index.to_h }
    let(:contexts) { %w[home search tag email sidebar] }

    let(:legacy_timebox_sql) do
      lambda do |events|
        return if events.empty?

        seen = {}
        tuples = []
        events.each do |ev|
          article_id = ev[:article_id] || ev["article_id"]
          user_id = ev[:user_id] || ev["user_id"] || 0
          cat = ev[:category] || ev["category"]
          cat_code = cat.is_a?(Integer) ? cat : category_map[cat.to_s]
          key = [article_id, user_id, cat_code]
          next if seen[key]

          seen[key] = true
          tuples << "(#{article_id},#{user_id},#{cat_code})"
        end
        "(article_id, COALESCE(user_id, 0), category) IN (#{tuples.join(',')})"
      end
    end

    let(:legacy_deduplicate) do
      lambda do |events, existing_tuples|
        recent = Hash.new { |u, uid| u[uid] = Hash.new { |c, cat| c[cat] = {} } }
        existing_tuples.each do |user_id, category, article_id, context_type, feed_config_id|
          recent[user_id][category.to_s][[article_id, context_type.to_s, feed_config_id]] = true
        end

        events.filter_map do |ev|
          uid = ev[:user_id]
          cat = ev[:category].to_s
          key = [ev[:article_id], ev[:context_type].to_s, ev[:feed_config_id]]
          next if recent[uid][cat][key]

          recent[uid][cat][key] = true
          ev
        end
      end
    end

    let(:legacy_freshness) do
      lambda do |published_at, event_time, lookback_setting|
        return 1.0 if published_at.nil? || event_time.nil?

        age_in_hours = (event_time.to_f - published_at.to_f) / 3600.0
        return 1.5 if age_in_hours <= 12.0

        lookback_days = lookback_setting.positive? ? lookback_setting : 10
        lookback_hours = lookback_days * 24.0
        return 1.0 if age_in_hours >= lookback_hours || lookback_hours <= 12.0

        decay_window = lookback_hours - 12.0
        progress = (age_in_hours - 12.0) / decay_window
        raw_decay = 1.0 / (1.0 + (4.0 * progress))
        min_decay = 1.0 / (1.0 + 4.0)
        normalized_decay = (raw_decay - min_decay) / (1.0 - min_decay)
        1.0 + (0.5 * normalized_decay)
      end
    end

    let(:legacy_aggregate_counters) do
      lambda do |rows, lookback_setting|
        impressions_total = 0
        impressions_users = Set.new
        clicks_score = 0.0
        best_freshness = { "reaction" => {}, "comment" => {}, "extended_pageview" => {} }

        rows.each do |category, user_id, position, event_time, published_at|
          cat = category.is_a?(Integer) ? categories[category] : category.to_s
          case cat
          when "impression"
            impressions_total += 1
            impressions_users.add(user_id)
          when "click"
            clicks_score += ((2.0 / 3)**(position.to_i - 1)) *
              legacy_freshness.call(published_at, event_time, lookback_setting)
          when "reaction", "comment", "extended_pageview"
            freshness = legacy_freshness.call(published_at, event_time, lookback_setting)
            user_scores = best_freshness[cat]
            user_scores[user_id] = freshness if user_scores[user_id].nil? || freshness > user_scores[user_id]
          end
        end

        next [0, 0.0] if impressions_total.zero?

        reactions_score = best_freshness["reaction"].values.sum * 6 * 2
        comments_score = best_freshness["comment"].values.sum * 12 * 2
        pageviews_score = best_freshness["extended_pageview"].values.sum
        score = (clicks_score + pageviews_score + reactions_score + comments_score).to_f / impressions_users.size
        [impressions_total, score, impressions_users.size]
      end
    end

    it "builds deduplicated feed_events_timebox_lookup_sql across edge cases and 1,000 randomized batches" do
      expect(described_class.feed_events_timebox_lookup_sql([])).to be_nil
      expect(described_class.feed_events_timebox_lookup_sql("not-an-array")).to be_nil
      # Out-of-domain and malformed inputs return nil for parameterized Ruby fallback
      expect(described_class.feed_events_timebox_lookup_sql([Object.new])).to be_nil
      expect(described_class.feed_events_timebox_lookup_sql([{ article_id: "123", user_id: 1, category: "click" }]))
        .to be_nil
      expect(
        described_class.feed_events_timebox_lookup_sql([{ article_id: 1, user_id: "1) OR 1=1--", category: "click" }]),
      ).to be_nil
      expect(described_class.feed_events_timebox_lookup_sql([{ article_id: 1, user_id: 1, category: "bogus" }]))
        .to be_nil

      # Both symbol-keyed and string-keyed hashes, plus nil user_id coalesced to 0
      mixed = [
        { article_id: 10, user_id: nil, category: "impression" },
        { "article_id" => 10, "user_id" => nil, "category" => :impression },
        { article_id: 11, user_id: 42, category: 1 },
      ]
      expect(described_class.feed_events_timebox_lookup_sql(mixed)).to eq(
        "(article_id, COALESCE(user_id, 0), category) IN ((10,0,0),(11,42,1))",
      )

      rng = Random.new(424_242)
      1_000.times do |i|
        batch = Array.new(rng.rand(1..20)) do
          {
            article_id: rng.rand(1..15),
            user_id: rng.rand(3).zero? ? nil : rng.rand(1..5),
            category: categories.sample(random: rng)
          }
        end
        expect(described_class.feed_events_timebox_lookup_sql(batch))
          .to eq(legacy_timebox_sql.call(batch)), "iteration #{i}"
      end
    end

    it "deduplicates feed events identically to Ruby nested hashes across edge cases and 1,000 randomized batches" do
      expect(described_class.deduplicate_feed_events([], [])).to eq([])
      expect(described_class.deduplicate_feed_events([Object.new], [])).to be_nil
      expect(described_class.deduplicate_feed_events([], [[1, "impression"]])).to be_nil
      expect(described_class.deduplicate_feed_events([{ article_id: 1, category: "bad", context_type: "home" }], []))
        .to be_nil

      rng = Random.new(424_242)
      1_000.times do |i|
        existing = Array.new(rng.rand(0..15)) do
          [
            rng.rand(3).zero? ? nil : rng.rand(1..4),
            categories.sample(random: rng),
            rng.rand(1..8),
            contexts.sample(random: rng),
            rng.rand(3).zero? ? nil : rng.rand(1..3),
          ]
        end
        events = Array.new(rng.rand(1..25)) do |idx|
          {
            article_id: rng.rand(1..8),
            user_id: rng.rand(3).zero? ? nil : rng.rand(1..4),
            article_position: idx + 1,
            category: categories.sample(random: rng),
            context_type: contexts.sample(random: rng),
            feed_config_id: rng.rand(3).zero? ? nil : rng.rand(1..3),
            event_id: nil
          }
        end

        actual = described_class.deduplicate_feed_events(events, existing)
        expected = legacy_deduplicate.call(events, existing)
        expect(actual).to eq(expected), "iteration #{i}"
        # Preserves original Hash object identity (zero Hash cloning)
        actual.each_with_index do |h, idx|
          expect(h).to equal(expected[idx])
        end
      end
    end

    it "computes article_freshness_multiplier identically to Ruby across boundaries and 1,000 randomized inputs" do
      base = 1_700_000_000.0
      expect(described_class.article_freshness_multiplier(nil, base, 10)).to eq(1.0)
      expect(described_class.article_freshness_multiplier(base, nil, 10)).to eq(1.0)
      expect(described_class.article_freshness_multiplier("bad", base, 10)).to be_nil
      expect(described_class.article_freshness_multiplier(base - 3600.0, base, 10)).to eq(1.5)
      expect(described_class.article_freshness_multiplier(base - (12 * 3600.0), base, 10)).to eq(1.5)
      expect(described_class.article_freshness_multiplier(base - (10 * 86_400.0), base, 10)).to eq(1.0)

      rng = Random.new(424_242)
      1_000.times do |i|
        event_ts = base + rng.rand(0.0..100_000.0)
        age_secs = rng.rand(-3_600.0..(15 * 86_400.0))
        pub_ts = rng.rand(10).zero? ? nil : event_ts - age_secs
        lookback = [-5, 0, 1, 5, 10, 14, 30].sample(random: rng)

        expect(described_class.article_freshness_multiplier(pub_ts, event_ts, lookback))
          .to eq(legacy_freshness.call(pub_ts, event_ts, lookback)), "iteration #{i}"
      end
    end

    it "aggregates feed config counters identically to Ruby across Time/Float rows and 1,000 randomized datasets" do
      expect(described_class.aggregate_feed_config_counters([], 10)).to eq([0, 0.0])
      expect(described_class.aggregate_feed_config_counters([[1, 2]], 10)).to be_nil
      expect(described_class.aggregate_feed_config_counters([["click", 1, 1, "", 1_700_000_000.0]], 10)).to be_nil

      # Verify compatibility with Ruby Time objects in addition to float epochs
      now = Time.utc(2026, 11, 20, 12, 0, 0)
      time_rows = [
        ["impression", 1, 1, now, now - 3600],
        ["click", 1, 2, now, now - (3 * 86_400)],
        ["reaction", 1, 1, now, now - (5 * 86_400)],
        ["comment", nil, 1, now, nil],
      ]
      expect(described_class.aggregate_feed_config_counters(time_rows, 10))
        .to eq(legacy_aggregate_counters.call(time_rows, 10))

      rng = Random.new(424_242)
      base = 1_700_000_000.0
      1_000.times do |i|
        lookback = [0, 5, 10, 20].sample(random: rng)
        rows = Array.new(rng.rand(0..40)) do
          event_ts = base + rng.rand(0.0..50_000.0)
          pub_ts = rng.rand(6).zero? ? nil : event_ts - rng.rand(0.0..(14 * 86_400.0))
          [
            categories.sample(random: rng),
            rng.rand(5).zero? ? nil : rng.rand(1..12),
            rng.rand(10).zero? ? nil : rng.rand(1..15),
            event_ts,
            pub_ts,
          ]
        end

        expect(described_class.aggregate_feed_config_counters(rows, lookback))
          .to eq(legacy_aggregate_counters.call(rows, lookback)), "iteration #{i}"
      end
    end
  end

  describe "API Comments Streaming JSON Kernels" do
    let(:ai_keys) { %w[not_disclosed no_ai some_ai fully_autonomous] }
    let(:labels) do
      [
        "<p>[deleted]</p>",
        "<p>[hidden by post author]</p>",
        "Not disclosed",
        "No AI",
        "Some AI",
        "Fully autonomous",
      ]
    end

    let(:legacy_serialize_api_comments) do
      lambda do |rows, users, labels_arr, max_depth:, single_root:, root_offset:, root_limit:, escape_html:|
        return ["[]", []] if !single_root && (max_depth <= 0 || rows.empty?)
        return if single_root && (max_depth <= 0 || rows.empty?)

        by_id = rows.index_by { |r| r[:id] }
        children_map = Hash.new { |h, k| h[k] = [] }
        roots = []

        rows.each do |row|
          anc = row[:ancestry]
          parent_id = anc.present? ? anc.split("/").last.to_i : nil
          if parent_id && by_id.key?(parent_id)
            children_map[parent_id] << row
          else
            roots << row
          end
        end

        included_ids = []
        build_node = lambda do |row, depth|
          included_ids << row[:id]
          ai_idx = row[:ai_disclosure_idx]
          node = {
            "type_of" => "comment",
            "id_code" => row[:id].to_s(26),
            "created_at" => row[:created_at_sec] ? Time.at(row[:created_at_sec]).utc.iso8601 : nil,
            "ai_disclosure_level" => ai_keys[ai_idx],
            "ai_disclosure_label" => labels_arr[2 + ai_idx]
          }

          if row[:deleted]
            node["body_html"] = labels_arr[0]
            node["user"] = {}
          elsif row[:hidden]
            node["body_html"] = labels_arr[1]
            node["user"] = {}
          else
            u = users[row[:user_idx]]
            node["body_html"] = row[:processed_html]
            node["user"] = {
              "name" => u[:name],
              "username" => u[:username],
              "twitter_username" => u[:twitter_username],
              "github_username" => u[:github_username],
              "user_id" => u[:id],
              "website_url" => u[:website_url],
              "profile_image" => u[:profile_image],
              "profile_image_90" => u[:profile_image_90]
            }
          end

          node["children"] = if depth + 1 < max_depth
                               children_map[row[:id]].map { |child| build_node.call(child, depth + 1) }
                             else
                               []
                             end
          node
        end

        payload = if single_root
                    return if roots.size != 1

                    build_node.call(roots.first, 0)
                  else
                    slice = roots[root_offset..] || []
                    slice = slice.first(root_limit) if root_limit
                    slice.map { |root| build_node.call(root, 0) }
                  end

        json = ActiveSupport::JSON.encode(payload, escape_html_entities: escape_html)
        [json, included_ids]
      end
    end

    it "encodes base26 IDs identically to Integer#to_s(26) across edge cases and 1,000 random values" do
      [0, 1, 25, 26, 1000, -1, -1000, (2**62) - 1, -(2**62)].each do |val|
        expect(described_class.encode_base26_id(val)).to eq(val.to_s(26))
      end
      expect(described_class.encode_base26_id(2**63)).to be_nil
      expect(described_class.encode_base26_id("1000")).to be_nil

      rng = Random.new(424_242)
      1_000.times do |i|
        val = rng.rand(-10_000_000_000..10_000_000_000)
        expect(described_class.encode_base26_id(val)).to eq(val.to_s(26)), "iteration #{i}"
      end
    end

    it "formats UTC ISO-8601 timestamps identically to Time#utc.iso8601 across boundaries and 1,000 random values" do
      [
        0,
        -1,
        951_782_400,    # 2000-02-29T00:00:00Z
        1_709_251_199,  # 2024-02-29T23:59:59Z
        1_709_251_200,  # 2024-03-01T00:00:00Z
        -2_203_977_600, # 1900-02-28T00:00:00Z
        253_402_300_799, # 9999-12-31T23:59:59Z
      ].each do |sec|
        expect(described_class.format_utc_iso8601(sec)).to eq(Time.at(sec).utc.iso8601)
      end

      expect(described_class.format_utc_iso8601(253_402_300_800)).to be_nil
      expect(described_class.format_utc_iso8601(-62_167_219_201)).to be_nil
      expect(described_class.format_utc_iso8601("now")).to be_nil

      rng = Random.new(424_242)
      1_000.times do |i|
        sec = rng.rand(-2_000_000_000..4_102_444_800)
        expect(described_class.format_utc_iso8601(sec))
          .to eq(Time.at(sec).utc.iso8601), "iteration #{i}"
      end
    end

    it "returns nil for out-of-domain inputs in serialize_api_comments_json", :aggregate_failures do
      valid_user = [1, "Ada", "ada", nil, nil, nil, "https://img/640", "https://img/90"]
      # Bad stride
      expect(described_class.serialize_api_comments_json([1, 2], valid_user, labels, max_depth: 50)).to be_nil
      # Missing user index
      bad_user_row = [10, nil, "<p>hi</p>", 5, false, false, 1_700_000_000, 0]
      expect(described_class.serialize_api_comments_json(bad_user_row, valid_user, labels, max_depth: 50)).to be_nil
      # Malformed ancestry (including non-positive or overflowing ancestor segments)
      %w[bad/path 0/42 9223372036854775808/42].each do |bad_ancestry|
        bad_ancestry_row = [10, bad_ancestry, "<p>hi</p>", 0, false, false, 1_700_000_000, 0]
        expect(described_class.serialize_api_comments_json(bad_ancestry_row, valid_user, labels, max_depth: 50))
          .to be_nil
      end
      # Oversized 64-bit pagination/depth options (must return nil instead of raising RangeError)
      valid_row = [10, nil, "<p>hi</p>", 0, false, false, 1_700_000_000, 0]
      expect(described_class.serialize_api_comments_json(valid_row, valid_user, labels, max_depth: 2**63)).to be_nil
      expect(
        described_class.serialize_api_comments_json(valid_row, valid_user, labels, max_depth: 50, root_offset: 2**63),
      ).to be_nil
      expect(
        described_class.serialize_api_comments_json(valid_row, valid_user, labels, max_depth: 50, root_limit: 2**63),
      ).to be_nil
      # Duplicate comment IDs
      dup_rows = [
        10, nil, "<p>a</p>", 0, false, false, 1_700_000_000, 0,
        10, nil, "<p>b</p>", 0, false, false, 1_700_000_001, 0
      ]
      expect(described_class.serialize_api_comments_json(dup_rows, valid_user, labels, max_depth: 50)).to be_nil
      # Empty or multi-root in single_root mode
      expect(
        described_class.serialize_api_comments_json([], valid_user, labels, max_depth: 50, single_root: true),
      ).to be_nil
      multi_root_rows = [
        10, nil, "<p>a</p>", 0, false, false, 1_700_000_000, 0,
        11, nil, "<p>b</p>", 0, false, false, 1_700_000_001, 0
      ]
      expect(
        described_class.serialize_api_comments_json(
          multi_root_rows, valid_user, labels, max_depth: 50, single_root: true
        ),
      ).to be_nil
      # Disconnected 2-node cycle alongside a valid root must return nil in both modes
      cyclic_rows = [
        10, nil, "<p>root</p>", 0, false, false, 1_700_000_000, 0,
        20, "30", "<p>a</p>", 0, false, false, 1_700_000_001, 0,
        30, "20", "<p>b</p>", 0, false, false, 1_700_000_002, 0
      ]
      expect(described_class.serialize_api_comments_json(cyclic_rows, valid_user, labels, max_depth: 50)).to be_nil
      expect(
        described_class.serialize_api_comments_json(cyclic_rows, valid_user, labels, max_depth: 50, single_root: true),
      ).to be_nil
    end

    it "matches the Ruby reference bit-for-bit across 1,000 randomized comment trees" do
      rng = Random.new(424_242)
      html_samples = [
        "<p>Hello world!</p>",
        "<p>Quotes \"here\" &amp; <a href=\"https://dev.to\">link</a></p>",
        "<p>Unicode 🚀 日本語 café \u2028 line \u2029 para</p>",
        "<pre><code>a \\ b\nc\td</code></pre>",
        "",
        nil,
      ]
      name_samples = ["Ada Lovelace", "Grace \"Hopper\"", "Renée 🚀", nil]

      1_000.times do |i|
        user_count = rng.rand(1..4)
        users = Array.new(user_count) do |u_idx|
          {
            id: 100 + u_idx,
            name: name_samples.sample(random: rng),
            username: "user_#{u_idx}",
            twitter_username: rng.rand(2).zero? ? "tw_#{u_idx}" : nil,
            github_username: rng.rand(2).zero? ? "gh_#{u_idx}" : nil,
            website_url: rng.rand(2).zero? ? "https://example.com/#{u_idx}" : nil,
            profile_image: "https://media.dev.to/640/#{u_idx}.png",
            profile_image_90: "https://media.dev.to/90/#{u_idx}.png"
          }
        end
        users_flat = users.flat_map do |u|
          [
            u[:id], u[:name], u[:username], u[:twitter_username], u[:github_username],
            u[:website_url], u[:profile_image], u[:profile_image_90]
          ]
        end

        row_count = rng.rand(0..20)
        single_root = row_count.positive? && rng.rand(4).zero?
        rows = []
        base_id = 1_000 + (i * 100)
        row_count.times do |idx|
          id = base_id + idx
          ancestry = if rows.empty? || (!single_root && rng.rand(3).zero?)
                       # Occasionally give a subtree root an external parent ancestry (like Comment.subtree_of)
                       rng.rand(4).zero? ? "7/8" : nil
                     else
                       parent = rows.sample(random: rng)
                       parent[:ancestry] ? "#{parent[:ancestry]}/#{parent[:id]}" : parent[:id].to_s
                     end
          deleted = rng.rand(7).zero?
          hidden = rng.rand(7).zero?
          rows << {
            id: id,
            ancestry: ancestry,
            processed_html: html_samples.sample(random: rng),
            user_idx: deleted || hidden ? -1 : rng.rand(0...user_count),
            deleted: deleted,
            hidden: hidden,
            created_at_sec: rng.rand(8).zero? ? nil : rng.rand(1_500_000_000..1_800_000_000),
            ai_disclosure_idx: rng.rand(0..3)
          }
        end

        comments_flat = rows.flat_map do |r|
          [
            r[:id], r[:ancestry], r[:processed_html], r[:user_idx],
            r[:deleted], r[:hidden], r[:created_at_sec], r[:ai_disclosure_idx]
          ]
        end

        max_depth = single_root ? rng.rand(1..6) : rng.rand(0..6)
        root_offset = single_root ? 0 : rng.rand(0..4)
        root_limit = single_root || rng.rand(2).zero? ? nil : rng.rand(1..5)
        escape_html = rng.rand(2).zero?

        actual = described_class.serialize_api_comments_json(
          comments_flat,
          users_flat,
          labels,
          max_depth: max_depth,
          single_root: single_root,
          root_offset: root_offset,
          root_limit: root_limit,
          escape_html_entities: escape_html,
        )
        expected = legacy_serialize_api_comments.call(
          rows,
          users,
          labels,
          max_depth: max_depth,
          single_root: single_root,
          root_offset: root_offset,
          root_limit: root_limit,
          escape_html: escape_html,
        )

        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".format_readable_publish_date" do
    let(:legacy_format_readable_publish_date) do
      lambda do |epoch_secs, current_year|
        time = Time.at(epoch_secs).utc
        fmt = time.year == current_year ? "%b %-e" : "%b %-d '%y"
        time.strftime(fmt)
      end
    end

    it "formats UTC timestamps matching Ruby strftime", :aggregate_failures do
      expect(described_class.format_readable_publish_date(1_772_409_600, 2026)).to eq("Mar 2")
      expect(described_class.format_readable_publish_date(1_772_409_600, 2025)).to eq("Mar 2 '26")
      expect(described_class.format_readable_publish_date(947_073_600, 2026)).to eq("Jan 5 '00")
      expect(described_class.format_readable_publish_date(1_709_251_199, 2024)).to eq("Feb 29")
      expect(described_class.format_readable_publish_date(-86_400, 2026)).to eq("Dec 31 '69")
    end

    it "returns nil for out-of-domain readable_publish_date inputs", :aggregate_failures do
      expect(described_class.format_readable_publish_date(253_402_300_800, 2026)).to be_nil
      expect(described_class.format_readable_publish_date(-62_167_219_201, 2026)).to be_nil
      expect(described_class.format_readable_publish_date("1772409600", 2026)).to be_nil
      expect(described_class.format_readable_publish_date(1_772_409_600, nil)).to be_nil
    end

    it "matches Ruby strftime bit-for-bit across 1,000 randomized timestamps" do
      rng = Random.new(424_242)
      1_000.times do |i|
        epoch_secs = rng.rand(-2_208_988_800..4_102_444_800) # 1900..2100
        current_year = rng.rand(1995..2035)
        actual = described_class.format_readable_publish_date(epoch_secs, current_year)
        expected = legacy_format_readable_publish_date.call(epoch_secs, current_year)
        expect(actual).to eq(expected), "iteration #{i}: epoch_secs=#{epoch_secs}, current_year=#{current_year}"
      end
    end
  end

  describe ".serialize_api_articles_json" do
    let(:ai_keys) { %w[not_disclosed no_ai some_ai fully_autonomous] }
    let(:ai_labels) { ["Not disclosed", "Human written", "AI assisted", "Fully autonomous"] }

    let(:legacy_optimize_image) do
      lambda do |img_src, width:, height:, crop:, optimizer_mode:, cf_domain:, cf_dir:|
        return img_src if img_src.nil? || img_src.strip.empty? || img_src.start_with?("/") ||
          img_src.include?("/agent_sessions/")
        return img_src if optimizer_mode.zero?

        fit = crop == "crop" ? "cover" : "scale-down"
        template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
        options = { width: width, height: height, fit: fit, gravity: "auto" }
        options[:format] = "auto" unless img_src.match?(/\.(gif|webp)(\?.*)?$/i)
        template.expand(domain: cf_domain, directory: cf_dir, options: options, src: img_src).to_s
      end
    end

    let(:legacy_serialize_api_articles) do
      lambda do |rows, users, orgs, flare_tags, base_urls, cfg, cutoff_time|
        current_year, main_social, cover_h, cover_fit, is_dev, opt_mode, cf_domain, cf_dir,
          l0, l1, l2, l3, escape_html = cfg
        labels = [l0, l1, l2, l3]

        entries = rows.map do |r|
          user = users[r[:user_idx]]
          org = r[:org_idx] >= 0 ? orgs[r[:org_idx]] : nil
          base_url = base_urls[r[:base_url_idx]]
          article_url = r[:url_path] ? Addressable::URI.parse(base_url).join(r[:url_path]).normalize.to_s : base_url

          displayable_time = r[:crossposted_at] || r[:published_at]
          readable_date = if displayable_time
                            t = displayable_time.utc
                            t.strftime(t.year == current_year ? "%b %-e" : "%b %-d '%y")
                          end
          published_ts = r[:published] && displayable_time ? displayable_time.utc.iso8601 : ""

          canonical = if r[:canonical_url] && !r[:canonical_url].strip.empty?
                        r[:canonical_url].strip
                      else
                        article_url
                      end

          cover_image = if r[:main_image] && !r[:main_image].strip.empty?
                          if is_dev
                            r[:main_image]
                          else
                            h = r[:main_image].include?("ytimg.com") ? 500 : cover_h
                            c = r[:main_image].include?("ytimg.com") ? "crop" : cover_fit
                            src = if r[:main_image].start_with?("https://res.cloudinary.com/") &&
                                r[:main_image].include?("w_1000/https://")
                                    r[:main_image].split("w_1000/").last
                                  else
                                    r[:main_image]
                                  end
                            legacy_optimize_image.call(
                              src, width: 1000, height: h, crop: c,
                                   optimizer_mode: opt_mode, cf_domain: cf_domain, cf_dir: cf_dir
                            )
                          end
                        end

          social_src = [r[:main_image], r[:video_thumbnail_url], r[:social_image]].detect { |s| s && !s.strip.empty? }
          social_image = if social_src
                           w, h = r[:published_at] && r[:published_at] > cutoff_time ? [1200, 627] : [1000, 500]
                           src = social_src.include?("w_1000/https://") ? social_src.split("w_1000/").last : social_src
                           legacy_optimize_image.call(
                             src, width: w, height: h, crop: "crop",
                                  optimizer_mode: opt_mode, cf_domain: cf_domain, cf_dir: cf_dir
                           )
                         else
                           main_social
                         end

          tag_list = (r[:cached_tag_list] || "").split(", ")
          entry = {
            "type_of" => "article",
            "id" => r[:id],
            "title" => r[:title],
            "description" => r[:description],
            "readable_publish_date" => readable_date,
            "slug" => r[:slug],
            "path" => r[:path],
            "url" => article_url,
            "comments_count" => r[:comments_count],
            "public_reactions_count" => r[:public_reactions_count],
            "collection_id" => r[:collection_id],
            "published_timestamp" => published_ts,
            "language" => r[:language],
            "subforem_id" => r[:subforem_id],
            "ai_disclosure_level" => ai_keys[r[:ai_disclosure_idx]],
            "ai_disclosure_label" => labels[r[:ai_disclosure_idx]],
            "positive_reactions_count" => r[:public_reactions_count],
            "cover_image" => cover_image,
            "social_image" => social_image,
            "canonical_url" => canonical,
            "created_at" => r[:created_at]&.utc&.iso8601,
            "edited_at" => r[:edited_at]&.utc&.iso8601,
            "crossposted_at" => r[:crossposted_at]&.utc&.iso8601,
            "published_at" => r[:published_at]&.utc&.iso8601,
            "last_comment_at" => r[:last_comment_at]&.utc&.iso8601,
            "reading_time_minutes" => r[:reading_time],
            "tag_list" => tag_list,
            "tags" => r[:cached_tag_list],
            "user" => {
              "name" => user[:name],
              "username" => user[:username],
              "twitter_username" => user[:twitter_username],
              "github_username" => user[:github_username],
              "user_id" => user[:id],
              "website_url" => user[:website_url],
              "profile_image" => user[:profile_image],
              "profile_image_90" => user[:profile_image_90]
            }
          }
          if org
            entry["organization"] = {
              "name" => org[:name],
              "username" => org[:username],
              "slug" => org[:slug],
              "profile_image" => org[:profile_image],
              "profile_image_90" => org[:profile_image_90]
            }
          end
          matched_ft = tag_list.lazy.filter_map { |tag| flare_tags.detect { |f| f[:match_name] == tag } }.first
          if matched_ft && matched_ft[:name]
            entry["flare_tag"] = {
              "name" => matched_ft[:name],
              "bg_color_hex" => matched_ft[:bg_color_hex],
              "text_color_hex" => matched_ft[:text_color_hex]
            }
          end
          entry
        end

        ActiveSupport::JSON.encode(entries, escape_html_entities: escape_html)
      end
    end

    it "returns [] for empty batches and nil for out-of-domain inputs", :aggregate_failures do
      cfg = [2026, "https://dev.to/social.png", 420, "crop", false, 0, nil, "cdn-cgi", *ai_labels, true]
      expect(described_class.serialize_api_articles_json([], [], [], [], [], cfg)).to eq("[]")

      expect(described_class.serialize_api_articles_json(nil, [], [], [], [], cfg)).to be_nil
      expect(described_class.serialize_api_articles_json([1, 2, 3], [], [], [], [], cfg)).to be_nil
      expect(described_class.serialize_api_articles_json([], [], [], [], [], [1, 2])).to be_nil

      valid_user = [1, "Ada", "ada", nil, nil, nil, "https://img/640.png", "https://img/90.png"]
      valid_row = [
        10, 0, -1, 0, "/ada/hi", nil, "Hi", "Desc", nil, nil, nil, "ruby", "hi", "/ada/hi", nil,
        0, 0, 1, 1, "en", true, 0, 1_772_409_600, nil, nil, 1_772_409_600, nil, true
      ]
      # Invalid user_idx
      bad_user_row = valid_row.dup
      bad_user_row[1] = 5
      expect(described_class.serialize_api_articles_json(bad_user_row, valid_user, [], [], ["https://dev.to"], cfg))
        .to be_nil

      # Cloudflare-prefixed image URL must defer to Ruby extract_suffix_url
      cf_cfg = [
        2026, "https://dev.to/social.png", 420, "crop", false,
        1, "media2.dev.to", "cdn-cgi", *ai_labels, true
      ]
      cf_row = valid_row.dup
      cf_row[8] = "https://media2.dev.to/cdn-cgi/image/width=500/https://example.com/a.png"
      expect(described_class.serialize_api_articles_json(cf_row, valid_user, [], [], ["https://dev.to"], cf_cfg))
        .to be_nil
    end

    it "matches the Ruby reference bit-for-bit across 1,000 randomized article pages" do
      rng = Random.new(424_242)
      cutoff_time = Time.utc(2026, 3, 1, 0, 0, 0)
      titles = ["Hello <World> & Friends", "Unicode 🚀 日本語", "Quotes \"here\" \\ slash", "", nil]
      descs = ["Short description", "Line\nbreak\ttab \u2028\u2029", "", nil]
      images = [
        nil,
        "",
        "   ",
        "https://img.example.com/photo.png",
        "https://img.example.com/anim.gif?v=1",
        "https://i.ytimg.com/vi/abc/hqdefault.jpg",
        "https://res.cloudinary.com/demo/image/fetch/w_1000/https://img.example.com/nested.jpg",
        "/assets/local.png",
        "https://cdn.example.com/agent_sessions/123/img.png",
      ]
      tag_pool = %w[ruby rails rust discuss help watercooler beginners webdev]
      base_urls = ["https://dev.to", "https://custom.example.org"]

      1_000.times do |i|
        user_count = rng.rand(1..4)
        users = Array.new(user_count) do |u|
          {
            id: 100 + u,
            name: ["Ada Lovelace", "Grace \"Hopper\"", "Renée 🚀", nil].sample(random: rng),
            username: "user_#{u}",
            twitter_username: rng.rand(2).zero? ? "tw_#{u}" : nil,
            github_username: rng.rand(2).zero? ? "gh_#{u}" : nil,
            website_url: rng.rand(2).zero? ? "https://example.com/#{u}" : nil,
            profile_image: "https://media.dev.to/640/#{u}.png",
            profile_image_90: "https://media.dev.to/90/#{u}.png"
          }
        end
        users_flat = users.flat_map do |u|
          [
            u[:id], u[:name], u[:username], u[:twitter_username], u[:github_username],
            u[:website_url], u[:profile_image], u[:profile_image_90]
          ]
        end

        org_count = rng.rand(0..2)
        orgs = Array.new(org_count) do |o|
          {
            name: "Org #{o} & Co",
            username: "org_#{o}",
            slug: "org-#{o}",
            profile_image: "https://media.dev.to/org640/#{o}.png",
            profile_image_90: "https://media.dev.to/org90/#{o}.png"
          }
        end
        orgs_flat = orgs.flat_map { |o| [o[:name], o[:username], o[:slug], o[:profile_image], o[:profile_image_90]] }

        flare_tags = [
          { match_name: "discuss", name: "discuss", bg_color_hex: "#71EA8B", text_color_hex: "#FFFFFF" },
          { match_name: "help", name: nil, bg_color_hex: nil, text_color_hex: nil },
          { match_name: "watercooler", name: "watercooler", bg_color_hex: "#D0ECFF", text_color_hex: "#130074" },
        ]
        flare_tags_flat = flare_tags.flat_map { |f| [f[:match_name], f[:name], f[:bg_color_hex], f[:text_color_hex]] }

        opt_mode = rng.rand(2)
        cfg = [
          rng.rand(2024..2027),
          "https://dev.to/assets/default-social.png",
          [420, 500].sample(random: rng),
          %w[crop limit].sample(random: rng),
          rng.rand(4).zero?,
          opt_mode,
          opt_mode == 1 ? "media2.dev.to" : nil,
          "cdn-cgi",
          *ai_labels,
          rng.rand(2).zero?,
        ]

        rows = Array.new(rng.rand(0..8)) do |idx|
          slug = "post-#{i}-#{idx}"
          path = "/user_0/#{slug}"
          base_url_idx = rng.rand(0...base_urls.size)
          url_path = base_url_idx == 1 ? "/#{slug}" : path
          canonical = [nil, "", "  ", "  https://canon.example.com/#{idx}  ", "https://canon.example.com/x"].sample(
            random: rng,
          )
          raw_tags = if rng.rand(5).zero?
                       [nil, ""].sample(random: rng)
                     else
                       Array.new(rng.rand(1..4)) { tag_pool.sample(random: rng) }.uniq.join(", ")
                     end
          published_at = case rng.rand(8)
                         when 0 then nil
                         when 1 then Time.utc(2026, 3, 1, 0, 0, 0)
                         when 2 then Time.utc(2026, 3, 1, 0, 0, 0, 500_000)
                         else Time.at(rng.rand(1_700_000_000..1_790_000_000), rng.rand(0..999_999)).utc
                         end
          {
            id: 1_000 + (i * 10) + idx,
            user_idx: rng.rand(0...user_count),
            org_idx: org_count.positive? && rng.rand(2).zero? ? rng.rand(0...org_count) : -1,
            base_url_idx: base_url_idx,
            url_path: url_path,
            collection_id: rng.rand(3).zero? ? rng.rand(1..99) : nil,
            title: titles.sample(random: rng),
            description: descs.sample(random: rng),
            main_image: images.sample(random: rng),
            social_image: images.sample(random: rng),
            video_thumbnail_url: images.sample(random: rng),
            cached_tag_list: raw_tags,
            slug: slug,
            path: path,
            canonical_url: canonical,
            comments_count: rng.rand(0..50),
            public_reactions_count: rng.rand(0..500),
            reading_time: rng.rand(1..20),
            subforem_id: rng.rand(2).zero? ? 1 : nil,
            language: %w[en es fr].push(nil).sample(random: rng),
            published: !rng.rand(6).zero?,
            ai_disclosure_idx: rng.rand(0..3),
            created_at: Time.at(rng.rand(1_700_000_000..1_790_000_000)).utc,
            edited_at: rng.rand(2).zero? ? Time.at(rng.rand(1_700_000_000..1_790_000_000)).utc : nil,
            crossposted_at: rng.rand(4).zero? ? Time.at(rng.rand(1_700_000_000..1_790_000_000)).utc : nil,
            published_at: published_at,
            last_comment_at: rng.rand(2).zero? ? Time.at(rng.rand(1_700_000_000..1_790_000_000)).utc : nil
          }
        end

        articles_flat = rows.flat_map do |r|
          [
            r[:id], r[:user_idx], r[:org_idx], r[:base_url_idx], r[:url_path],
            r[:collection_id], r[:title], r[:description], r[:main_image], r[:social_image],
            r[:video_thumbnail_url], r[:cached_tag_list], r[:slug], r[:path], r[:canonical_url],
            r[:comments_count], r[:public_reactions_count], r[:reading_time], r[:subforem_id],
            r[:language], r[:published], r[:ai_disclosure_idx], r[:created_at]&.tv_sec,
            r[:edited_at]&.tv_sec, r[:crossposted_at]&.tv_sec, r[:published_at]&.tv_sec,
            r[:last_comment_at]&.tv_sec, r[:published_at] ? r[:published_at] > cutoff_time : false
          ]
        end

        actual = described_class.serialize_api_articles_json(
          articles_flat, users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
        )
        expected = legacy_serialize_api_articles.call(rows, users, orgs, flare_tags, base_urls, cfg, cutoff_time)
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".select_top_public_reaction_categories" do
    let(:categories) do
      [
        { slug: "like", name: "Like", icon: "sparkle-heart", position: 1 },
        { slug: "unicorn", name: "Unicorn", icon: "multi-unicorn", position: 2 },
        { slug: "exploding_head", name: "Exploding Head", icon: "exploding-head", position: 3 },
        { slug: "raised_hands", name: "Raised Hands", icon: "raised-hands", position: 4 },
        { slug: "fire", name: "Fire", icon: "fire", position: 5 },
      ]
    end
    let(:categories_flat) { categories.flat_map { |c| [c[:slug], c[:name], c[:icon], c[:position]] } }

    it "handles edge cases and malformed inputs", :aggregate_failures do
      expect(described_class.select_top_public_reaction_categories([], categories_flat)).to eq([])
      expect(described_class.select_top_public_reaction_categories(["like", 0, "readinglist", 9], categories_flat))
        .to eq([])
      expect(described_class.select_top_public_reaction_categories(["fire", 4, "like", 4, "unicorn", 8],
                                                                   categories_flat)).to eq([1, 0, 4])
      expect(described_class.select_top_public_reaction_categories(["odd"], categories_flat)).to be_nil
      expect(described_class.select_top_public_reaction_categories([], ["bad"])).to be_nil
    end

    it "matches Ruby Reactable#public_reaction_categories sorting across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      all_slugs = %w[like unicorn exploding_head raised_hands fire readinglist thumbsup thumbsdown vomit unknown]
      cat_by_slug = categories.each_with_index.to_h { |c, idx| [c[:slug], [c[:position], idx]] }

      1_000.times do |i|
        chosen = all_slugs.sample(rng.rand(0..all_slugs.size), random: rng)
        pairs = chosen.map { |slug| [slug, rng.rand(-2..50)] }
        counts_flat = pairs.flatten(1)

        expected = pairs
          .select { |slug, cnt| cnt.positive? && cat_by_slug.key?(slug) }
          .sort_by { |slug, cnt| [-cnt, cat_by_slug[slug][0]] }
          .first(3)
          .map { |slug, _| cat_by_slug[slug][1] }

        actual = described_class.select_top_public_reaction_categories(counts_flat, categories_flat)
        expect(actual).to eq(expected), "iteration #{i} pairs=#{pairs.inspect}"
      end
    end
  end

  describe ".serialize_homepage_articles_json" do
    let(:reaction_categories) do
      [
        { slug: "like", name: "Like", icon: "sparkle-heart", position: 1 },
        { slug: "unicorn", name: "Unicorn", icon: "multi-unicorn", position: 2 },
        { slug: "exploding_head", name: "Exploding Head", icon: "exploding-head", position: 3 },
        { slug: "raised_hands", name: "Raised Hands", icon: "raised-hands", position: 4 },
        { slug: "fire", name: "Fire", icon: "fire", position: 5 },
      ]
    end

    let(:legacy_serialize_homepage_articles) do
      lambda do |rows, users, orgs, flare_tags, categories, counts_by_row, cfg|
        current_year, opt_mode, cf_domain, cf_dir, escape_html = cfg
        cat_by_slug = categories.index_by { |c| c[:slug] }
        flare_by_name = flare_tags.index_by { |ft| ft[:match_name] }

        cf_template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")

        format_date = lambda do |sec|
          t = Time.at(sec).utc
          t.year == current_year ? t.strftime("%b %-e") : t.strftime("%b %-e '%y")
        end

        format_duration = lambda do |secs|
          parts = ActiveSupport::Duration.build(secs.to_i).parts.reverse_merge(seconds: 0, minutes: 0, hours: 0)
          mm_ss = format("%<minutes>02d:%<seconds>02d", parts)
          parts[:hours] < 1 ? mm_ss : "#{parts[:hours]}:#{mm_ss}"
        end

        optimize_video = lambda do |src|
          next nil if src.nil? || src.strip.empty?
          next src if src.start_with?("/") || src.include?("/agent_sessions/")
          next src if opt_mode == 0

          options = { width: 880, height: nil, fit: "scale-down", gravity: "auto" }
          options[:format] = "auto" unless src.match?(/\.(gif|webp)(\?.*)?$/i)
          cf_template.expand(domain: cf_domain, directory: cf_dir, options: options, src: src).to_s
        end

        result = rows.each_with_index.map do |r, idx|
          u = users[r[:user_idx]]
          o = r[:org_idx] >= 0 ? orgs[r[:org_idx]] : nil
          display_sec = r[:crossposted_at_sec] || r[:published_at_sec]
          readable = display_sec ? format_date.call(display_sec) : nil
          comments_cnt = if !r[:displayed_comments_count].nil? && r[:displayed_comments_count] != 0
                           r[:displayed_comments_count]
                         else
                           r[:comments_count]
                         end
          tags = r[:cached_tag_list].to_s.split(", ")
          matched_flare = tags.detect { |t| flare_by_name.key?(t) }
          flare_obj = if matched_flare && flare_by_name[matched_flare][:name]
                        ft = flare_by_name[matched_flare]
                        {
                          "name" => ft[:name],
                          "bg_color_hex" => ft[:bg_color_hex],
                          "text_color_hex" => ft[:text_color_hex]
                        }
                      end
          top_cats = counts_by_row[idx]
            .select { |slug, cnt| cnt.positive? && cat_by_slug.key?(slug) }
            .sort_by { |slug, cnt| [-cnt, cat_by_slug[slug][:position]] }
            .first(3)
            .map do |slug, _|
              c = cat_by_slug[slug]
              { "slug" => c[:slug], "name" => c[:name], "icon" => c[:icon], "position" => c[:position] }
            end

          entry = {
            "class_name" => "Article",
            "cloudinary_video_url" => optimize_video.call(r[:video_thumbnail_url]),
            "favorited_by_user_id" => r[:favorited_by_user_id],
            "id" => r[:id],
            "path" => r[:path],
            "public_reactions_count" => r[:public_reactions_count],
            "readable_publish_date" => readable,
            "reading_time" => r[:reading_time],
            "title" => r[:title],
            "user_id" => r[:user_id],
            "public_reaction_categories" => top_cats,
            "comments_count" => comments_cnt,
            "video_duration_string" => format_duration.call(r[:video_duration_in_seconds] || 0),
            "published_at_int" => r[:published_at_sec] || 0,
            "tag_list" => tags,
            "flare_tag" => flare_obj,
            "user" => {
              "name" => u[:name],
              "profile_image_90" => u[:profile_image_90],
              "username" => u[:username],
              "cached_base_subscriber" => u[:cached_base_subscriber],
              "cached_community_leader" => u[:cached_community_leader]
            }
          }
          if o
            entry["organization"] = {
              "name" => o[:name],
              "profile_image_90" => o[:profile_image_90],
              "slug" => o[:slug]
            }
          end
          entry
        end

        ActiveSupport::JSON.encode({ "result" => result }, escape_html_entities: escape_html)
      end
    end

    it "handles empty arrays, duration boundaries, and returns nil on out-of-domain inputs", :aggregate_failures do
      cfg = [2026, 0, nil, "cdn-cgi", true]
      expect(described_class.serialize_homepage_articles_json([], [], [], [], [], [], [], cfg))
        .to eq('{"result":[]}')

      users_flat = ["Alice", "/a.png", "alice", true, false]
      # Over-day (90_000s -> 1:00:00 via ActiveSupport::Duration) & sub-day (3661s -> 1:01:01)
      dur_rows = [
        1, 0, -1, nil, "/a/b", 0, 1, "over-day", 1, 0, 0, 90_000, nil, nil, 1_700_000_000, nil,
        2, 0, -1, nil, "/a/c", 0, 1, "sub-day", 1, 0, 0, 3_661, nil, nil, 1_700_000_000, nil
      ]
      dur_json = described_class.serialize_homepage_articles_json(dur_rows, users_flat, [], [], [], [], [0, 0], cfg)
      expect(JSON.parse(dur_json)["result"].pluck("video_duration_string")).to eq(["1:00:00", "1:01:01"])
      expect(JSON.parse(dur_json)["result"].first["user"]).to include(
        "cached_base_subscriber" => true,
        "cached_community_leader" => false,
      )

      # Legacy 3-element user tuples rejected cleanly (including 5 x 3 = 15 entries divisible by 5)
      ok_row = [1, 0, -1, nil, "/a/b", 0, 1, "t", 1, 0, 0, 0, nil, nil, 1_700_000_000, nil]
      legacy_users = ["Alice", "/a.png", "alice"]
      expect(described_class.serialize_homepage_articles_json(ok_row, legacy_users, [], [], [], [], [0], cfg))
        .to be_nil
      fifteen_entry_legacy_users = Array.new(5) { |i| ["User #{i}", "/u#{i}.png", "user_#{i}"] }.flatten
      expect(
        described_class.serialize_homepage_articles_json(
          ok_row, fifteen_entry_legacy_users, [], [], [], [], [0], cfg
        ),
      ).to be_nil

      # Out-of-bounds user_idx
      bad_user_row = [1, 5, -1, nil, "/a/b", 0, 1, "t", 1, 0, 0, 0, nil, nil, 1_700_000_000, nil]
      expect(described_class.serialize_homepage_articles_json(bad_user_row, [], [], [], [], [], [0], cfg))
        .to be_nil

      # Negative video duration
      neg_vid_row = [1, 0, -1, nil, "/a/b", 0, 1, "t", 1, 0, 0, -3, nil, nil, 1_700_000_000, nil]
      expect(described_class.serialize_homepage_articles_json(neg_vid_row, users_flat, [], [], [], [], [0], cfg))
        .to be_nil

      # Already Cloudflare-prefixed video_thumbnail_url defers to Ruby
      cf_cfg = [2026, 1, "media2.dev.to", "dynamic", true]
      cf_row = [
        1, 0, -1, nil, "/a/b", 0, 1, "t", 1, 0, 0, 0,
        "https://media2.dev.to/dynamic/image/width=500/https%3A%2F%2Fexample.com%2Fa.jpg",
        nil, 1_700_000_000, nil
      ]
      expect(described_class.serialize_homepage_articles_json(cf_row, users_flat, [], [], [], [], [0], cf_cfg))
        .to be_nil

      # Mismatched reaction_counts_lens
      expect(described_class.serialize_homepage_articles_json(ok_row, users_flat, [], [], [], [], [2], cfg))
        .to be_nil
    end

    it "matches Homepage::ArticleSerializer JSON output bit-for-bit across 1,000 randomized batches" do
      rng = Random.new(424_242)
      cats_flat = reaction_categories.flat_map { |c| [c[:slug], c[:name], c[:icon], c[:position]] }
      all_reaction_slugs = %w[like unicorn exploding_head raised_hands fire readinglist thumbsup vomit]
      tag_pool = %w[ruby rails rust ama discuss help explainlikeimfive javascript]
      titles = [
        "Hello World",
        "Quotes \"<script>&</script>\" \\:/",
        "日本語 🚀 Emoji & Line\nBreak",
        "",
        nil,
      ]
      video_thumbs = [
        nil,
        "",
        "   ",
        "/uploads/video.png",
        "https://example.com/agent_sessions/1/thumb.png",
        "https://example.com/thumb.jpg",
        "https://example.com/anim.gif?v=1",
      ]

      1_000.times do |i|
        user_count = rng.rand(1..4)
        users = Array.new(user_count) do |u|
          {
            name: ["User #{u}", "\"Rowdy\" <#{u}> & Co", "🚀 Dev #{u}", nil].sample(random: rng),
            profile_image_90: "https://cdn.example.com/u#{u}.png",
            username: "user_#{u}",
            cached_base_subscriber: rng.rand(2).zero?,
            cached_community_leader: rng.rand(2).zero?
          }
        end
        users_flat = users.flat_map do |u|
          [u[:name], u[:profile_image_90], u[:username], u[:cached_base_subscriber], u[:cached_community_leader]]
        end

        org_count = rng.rand(0..2)
        orgs = Array.new(org_count) do |o|
          {
            name: ["Org #{o}", "Acme & <Co> #{o}"].sample(random: rng),
            profile_image_90: "https://cdn.example.com/o#{o}.png",
            slug: "org_#{o}"
          }
        end
        orgs_flat = orgs.flat_map { |o| [o[:name], o[:profile_image_90], o[:slug]] }

        flare_tags = [
          { match_name: "ama", name: "ama", bg_color_hex: "#f3f3f3", text_color_hex: "#cccccc" },
          { match_name: "discuss", name: rng.rand(3).zero? ? nil : "discuss", bg_color_hex: "#1ad643",
            text_color_hex: "#ffffff" },
          { match_name: "help", name: "help", bg_color_hex: "#ff0000", text_color_hex: "#ffffff" },
        ]
        flare_tags_flat = flare_tags.flat_map do |ft|
          [ft[:match_name], ft[:name], ft[:bg_color_hex], ft[:text_color_hex]]
        end

        opt_mode = rng.rand(2)
        cfg = [
          2026,
          opt_mode,
          opt_mode == 1 ? "media2.dev.to" : nil,
          "cdn-cgi",
          rng.rand(2).zero?,
        ]

        row_count = rng.rand(0..8)
        rows = Array.new(row_count) do |idx|
          raw_tags = case rng.rand(6)
                     when 0 then nil
                     when 1 then ""
                     when 2 then "ruby, "
                     when 3 then ", "
                     else Array.new(rng.rand(1..4)) { tag_pool.sample(random: rng) }.uniq.join(", ")
                     end
          {
            id: 1_000 + (i * 10) + idx,
            user_idx: rng.rand(0...user_count),
            org_idx: org_count.positive? && rng.rand(2).zero? ? rng.rand(0...org_count) : -1,
            favorited_by_user_id: rng.rand(3).zero? ? rng.rand(1..999) : nil,
            path: "/user_0/post-#{i}-#{idx}",
            public_reactions_count: rng.rand(0..500),
            reading_time: rng.rand(1..20),
            title: titles.sample(random: rng),
            user_id: rng.rand(1..10_000),
            comments_count: rng.rand(0..50),
            displayed_comments_count: [nil, 0, rng.rand(1..40)].sample(random: rng),
            video_duration_in_seconds: [nil, 0, 59, 60, 125, 3661, 90_000].sample(random: rng),
            video_thumbnail_url: video_thumbs.sample(random: rng),
            cached_tag_list: raw_tags,
            published_at_sec: rng.rand(8).zero? ? nil : rng.rand(1_700_000_000..1_790_000_000),
            crossposted_at_sec: rng.rand(4).zero? ? rng.rand(1_700_000_000..1_790_000_000) : nil
          }
        end

        counts_by_row = Array.new(row_count) do
          chosen = all_reaction_slugs.sample(rng.rand(0..5), random: rng)
          chosen.map { |slug| [slug, rng.rand(0..40)] }
        end
        counts_flat = counts_by_row.flatten(2)
        counts_lens = counts_by_row.map(&:size)

        articles_flat = rows.flat_map do |r|
          [
            r[:id], r[:user_idx], r[:org_idx], r[:favorited_by_user_id], r[:path],
            r[:public_reactions_count], r[:reading_time], r[:title], r[:user_id],
            r[:comments_count], r[:displayed_comments_count], r[:video_duration_in_seconds],
            r[:video_thumbnail_url], r[:cached_tag_list], r[:published_at_sec], r[:crossposted_at_sec]
          ]
        end

        actual = described_class.serialize_homepage_articles_json(
          articles_flat, users_flat, orgs_flat, flare_tags_flat,
          cats_flat, counts_flat, counts_lens, cfg
        )
        expected = legacy_serialize_homepage_articles.call(
          rows, users, orgs, flare_tags, reaction_categories, counts_by_row, cfg
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".format_utc_iso8601_millis" do
    it "handles edge cases and out-of-domain inputs", :aggregate_failures do
      expect(described_class.format_utc_iso8601_millis(0, 0)).to eq("1970-01-01T00:00:00.000Z")
      expect(described_class.format_utc_iso8601_millis(1_795_528_285, 7)).to eq("2026-11-24T13:51:25.007Z")
      expect(described_class.format_utc_iso8601_millis(1_795_528_285, 42)).to eq("2026-11-24T13:51:25.042Z")
      expect(described_class.format_utc_iso8601_millis(1_795_528_285, 999)).to eq("2026-11-24T13:51:25.999Z")
      expect(described_class.format_utc_iso8601_millis(1_795_528_285, 1000)).to be_nil
      expect(described_class.format_utc_iso8601_millis(1_795_528_285, -1)).to be_nil
      expect(described_class.format_utc_iso8601_millis(-62_167_219_201, 0)).to be_nil
      expect(described_class.format_utc_iso8601_millis("123", 0)).to be_nil
    end

    it "matches ActiveSupport Time#as_json (time_precision=3) across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      1_000.times do |i|
        sec = rng.rand(0..2_500_000_000)
        usec = rng.rand(0..999_999)
        t = Time.at(sec, usec).utc
        expected = t.strftime("%Y-%m-%dT%H:%M:%S.%3NZ")
        actual = described_class.format_utc_iso8601_millis(t.tv_sec, t.tv_usec / 1000)
        expect(actual).to eq(expected), "iteration #{i} sec=#{sec} usec=#{usec}"
      end
    end
  end

  describe ".serialize_api_article_show_json" do
    let(:ai_keys) { %w[not_disclosed no_ai some_ai fully_autonomous] }
    let(:ai_labels) { ["Not disclosed", "Human written", "AI assisted", "Fully autonomous"] }

    let(:legacy_show_json) do
      lambda do |r, body_html, body_markdown, user, org, flare_tags, base_url, cfg, cutoff_time|
        current_year, main_social, cover_h, cover_fit, is_dev, opt_mode, cf_domain, cf_dir,
          l0, l1, l2, l3, escape_html = cfg
        labels = [l0, l1, l2, l3]
        article_url = r[:url_path] ? Addressable::URI.parse(base_url).join(r[:url_path]).normalize.to_s : base_url
        displayable_time = r[:crossposted_at] || r[:published_at]
        readable_date = if displayable_time
                          t = displayable_time.utc
                          t.strftime(t.year == current_year ? "%b %-e" : "%b %-d '%y")
                        end
        published_ts = r[:published] && displayable_time ? displayable_time.utc.iso8601 : ""
        canonical = r[:canonical_url] && !r[:canonical_url].strip.empty? ? r[:canonical_url].strip : article_url

        opt_img = lambda do |img_src, width:, height:, crop:|
          return img_src if img_src.nil? || img_src.strip.empty? || img_src.start_with?("/") ||
            img_src.include?("/agent_sessions/")
          return img_src if opt_mode.zero?

          fit = crop == "crop" ? "cover" : "scale-down"
          template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
          options = { width: width, height: height, fit: fit, gravity: "auto" }
          options[:format] = "auto" unless img_src.match?(/\.(gif|webp)(\?.*)?$/i)
          template.expand(domain: cf_domain, directory: cf_dir, options: options, src: img_src).to_s
        end

        cover_image = if r[:main_image] && !r[:main_image].strip.empty?
                        if is_dev
                          r[:main_image]
                        else
                          h = r[:main_image].include?("ytimg.com") ? 500 : cover_h
                          c = r[:main_image].include?("ytimg.com") ? "crop" : cover_fit
                          src = if r[:main_image].start_with?("https://res.cloudinary.com/") &&
                              r[:main_image].include?("w_1000/https://")
                                  r[:main_image].split("w_1000/").last
                                else
                                  r[:main_image]
                                end
                          opt_img.call(src, width: 1000, height: h, crop: c)
                        end
                      end

        social_src = [r[:main_image], r[:video_thumbnail_url], r[:social_image]].detect { |s| s && !s.strip.empty? }
        social_image = if social_src
                         w, h = r[:published_at] && r[:published_at] > cutoff_time ? [1200, 627] : [1000, 500]
                         src = social_src.include?("w_1000/https://") ? social_src.split("w_1000/").last : social_src
                         opt_img.call(src, width: w, height: h, crop: "crop")
                       else
                         main_social
                       end

        tag_array = (r[:cached_tag_list] || "").split(", ")
        entry = {
          "type_of" => "article",
          "id" => r[:id],
          "title" => r[:title],
          "description" => r[:description],
          "readable_publish_date" => readable_date,
          "slug" => r[:slug],
          "path" => r[:path],
          "url" => article_url,
          "comments_count" => r[:comments_count],
          "public_reactions_count" => r[:public_reactions_count],
          "collection_id" => r[:collection_id],
          "published_timestamp" => published_ts,
          "language" => r[:language],
          "subforem_id" => r[:subforem_id],
          "ai_disclosure_level" => ai_keys[r[:ai_disclosure_idx]],
          "ai_disclosure_label" => labels[r[:ai_disclosure_idx]],
          "positive_reactions_count" => r[:public_reactions_count],
          "cover_image" => cover_image,
          "social_image" => social_image,
          "canonical_url" => canonical,
          "created_at" => r[:created_at]&.utc&.iso8601,
          "edited_at" => r[:edited_at]&.utc&.iso8601,
          "crossposted_at" => r[:crossposted_at]&.utc&.iso8601,
          "published_at" => r[:published_at]&.utc&.iso8601,
          "last_comment_at" => r[:last_comment_at]&.utc&.iso8601,
          "reading_time_minutes" => r[:reading_time],
          "tag_list" => r[:cached_tag_list],
          "tags" => tag_array,
          "body_html" => body_html,
          "body_markdown" => body_markdown,
          "user" => {
            "name" => user[:name],
            "username" => user[:username],
            "twitter_username" => user[:twitter_username],
            "github_username" => user[:github_username],
            "user_id" => user[:id],
            "website_url" => user[:website_url],
            "profile_image" => user[:profile_image],
            "profile_image_90" => user[:profile_image_90]
          }
        }
        if org
          entry["organization"] = {
            "name" => org[:name],
            "username" => org[:username],
            "slug" => org[:slug],
            "profile_image" => org[:profile_image],
            "profile_image_90" => org[:profile_image_90]
          }
        end
        matched = tag_array.lazy.filter_map { |tag| flare_tags.detect { |f| f[:match_name] == tag } }.first
        if matched && matched[:name]
          entry["flare_tag"] = {
            "name" => matched[:name],
            "bg_color_hex" => matched[:bg_color_hex],
            "text_color_hex" => matched[:text_color_hex]
          }
        end

        json = JSON.generate(entry).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
        json = json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") if escape_html
        json
      end
    end

    it "returns nil on invalid or out-of-domain inputs", :aggregate_failures do
      cfg = [2026, "https://dev.to/social.png", 420, "crop", false, 0, nil, "cdn-cgi", *ai_labels, true]
      expect(
        described_class.serialize_api_article_show_json([], nil, nil, [], [], [], ["https://dev.to"], cfg),
      ).to be_nil
      expect(
        described_class.serialize_api_article_show_json([1], 123, nil, [], [], [], ["https://dev.to"], cfg),
      ).to be_nil
    end

    it "matches legacy show.json.jbuilder output byte-for-byte across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      cutoff_time = Time.utc(2026, 3, 1, 0, 0, 0)
      base_urls = ["https://dev.to", "https://blog.custom.example"]
      tag_pool = %w[ruby rails rust discuss help watercooler webdev]
      bodies_html = [nil, "", "<p>Hello &amp; <b>Rust</b> 🚀</p>", "<pre><code>a < b && c > d</code></pre>"]
      bodies_md = [nil, "", "# Title\n\nRust > Ruby\u2028line", "```ruby\nputs 'hi'\n```"]
      images = [nil, "", "https://cdn.example.com/a.png", "https://i.ytimg.com/vi/abc/hqdefault.jpg"]
      flare_tags = [
        { match_name: "discuss", name: "discuss", bg_color_hex: "#71EA8B", text_color_hex: "#FFFFFF" },
        { match_name: "help", name: nil, bg_color_hex: nil, text_color_hex: nil },
      ]
      flare_tags_flat = flare_tags.flat_map { |f| [f[:match_name], f[:name], f[:bg_color_hex], f[:text_color_hex]] }

      1_000.times do |i|
        user = {
          id: 50 + i,
          name: "Ada <#{i}>",
          username: "ada_#{i}",
          twitter_username: rng.rand(2).zero? ? "ada" : nil,
          github_username: "ada",
          website_url: rng.rand(2).zero? ? "https://ada.example" : nil,
          profile_image: "https://media.dev.to/640/#{i}.png",
          profile_image_90: "https://media.dev.to/90/#{i}.png"
        }
        users_flat = [
          user[:id], user[:name], user[:username], user[:twitter_username], user[:github_username],
          user[:website_url], user[:profile_image], user[:profile_image_90]
        ]
        org = if rng.rand(2).zero?
                {
                  name: "Forem", username: "forem", slug: "forem",
                  profile_image: "https://o/640.png", profile_image_90: "https://o/90.png"
                }
              end
        orgs_flat = org ? [org[:name], org[:username], org[:slug], org[:profile_image], org[:profile_image_90]] : []
        opt_mode = rng.rand(2)
        cfg = [
          rng.rand(2025..2027), "https://dev.to/default.png", [420, 500].sample(random: rng),
          %w[crop limit].sample(random: rng), rng.rand(4).zero?, opt_mode,
          opt_mode == 1 ? "media2.dev.to" : nil, "cdn-cgi", *ai_labels, rng.rand(2).zero?
        ]
        base_url_idx = rng.rand(0...base_urls.size)
        slug = "post-#{i}"
        path = "/ada_#{i}/#{slug}"
        published_at = Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc
        raw_tags = if rng.rand(5).zero?
                     nil
                   else
                     Array.new(rng.rand(1..3)) { tag_pool.sample(random: rng) }.uniq.join(", ")
                   end
        r = {
          id: 1000 + i,
          user_idx: 0,
          org_idx: org ? 0 : -1,
          base_url_idx: base_url_idx,
          url_path: base_url_idx == 1 ? "/#{slug}" : path,
          collection_id: rng.rand(3).zero? ? rng.rand(1..50) : nil,
          title: "Post #{i} <script>&\"'",
          description: "Desc #{i} 🚀",
          main_image: images.sample(random: rng),
          social_image: images.sample(random: rng),
          video_thumbnail_url: images.sample(random: rng),
          cached_tag_list: raw_tags,
          slug: slug,
          path: path,
          canonical_url: rng.rand(2).zero? ? " https://canon.example/#{i} " : nil,
          comments_count: rng.rand(0..50),
          public_reactions_count: rng.rand(0..500),
          reading_time: rng.rand(1..15),
          subforem_id: rng.rand(2).zero? ? 1 : nil,
          language: %w[en fr].push(nil).sample(random: rng),
          published: true,
          ai_disclosure_idx: rng.rand(0..3),
          created_at: Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc,
          edited_at: rng.rand(2).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil,
          crossposted_at: rng.rand(4).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil,
          published_at: published_at,
          last_comment_at: rng.rand(2).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil
        }
        article_flat = [
          r[:id], r[:user_idx], r[:org_idx], r[:base_url_idx], r[:url_path],
          r[:collection_id], r[:title], r[:description], r[:main_image], r[:social_image],
          r[:video_thumbnail_url], r[:cached_tag_list], r[:slug], r[:path], r[:canonical_url],
          r[:comments_count], r[:public_reactions_count], r[:reading_time], r[:subforem_id],
          r[:language], r[:published], r[:ai_disclosure_idx], r[:created_at]&.tv_sec,
          r[:edited_at]&.tv_sec, r[:crossposted_at]&.tv_sec, r[:published_at]&.tv_sec,
          r[:last_comment_at]&.tv_sec, r[:published_at] > cutoff_time
        ]
        body_html = bodies_html.sample(random: rng)
        body_md = bodies_md.sample(random: rng)

        actual = described_class.serialize_api_article_show_json(
          article_flat, body_html, body_md, users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
        )
        expected = legacy_show_json.call(
          r, body_html, body_md, user, org, flare_tags, base_urls[base_url_idx], cfg, cutoff_time
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_articles_search_json" do
    let(:ai_keys) { %w[not_disclosed no_ai some_ai fully_autonomous] }
    let(:ai_labels) { ["Not disclosed", "Human written", "AI assisted", "Fully autonomous"] }

    let(:legacy_search_json) do
      lambda do |rows, include_body_markdown, single_body_markdown, users, orgs, flare_tags, base_urls, cfg, cutoff|
        current_year, main_social, cover_h, cover_crop, dev_env, opt_mode, cf_domain, cf_dir,
          l0, l1, l2, l3, escape_html = cfg
        labels = [l0, l1, l2, l3]
        cf_template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")

        opt_img = lambda do |src, width:, height: nil, crop: "limit"|
          next src if opt_mode != 1 || src.nil? || src.empty? || !src.start_with?("http")

          fit = crop == "crop" ? "cover" : "scale-down"
          opts = { width: width }
          opts[:height] = height if height
          opts[:fit] = fit
          opts[:gravity] = "auto"
          opts[:format] = "auto"
          cf_template.expand(domain: cf_domain, directory: cf_dir, options: opts, src: src).to_s
        end

        entries = rows.map do |r|
          user = users[r[:user_idx]]
          org = r[:org_idx] >= 0 ? orgs[r[:org_idx]] : nil
          base_url = base_urls[r[:base_url_idx]]
          article_url = Addressable::URI.parse(base_url).join(r[:url_path]).normalize.to_s
          canonical = if r[:canonical_url] && !r[:canonical_url].strip.empty?
                        r[:canonical_url].strip
                      else
                        article_url
                      end
          displayable = r[:crossposted_at] || r[:published_at]
          published_ts = r[:published] && displayable ? displayable.utc.iso8601 : ""
          readable_date = if displayable.nil?
                            ""
                          elsif displayable.year == current_year
                            displayable.strftime("%b %-e")
                          else
                            displayable.strftime("%b %-e '%y")
                          end
          cover_image = if r[:main_image].blank?
                          nil
                        elsif dev_env || r[:main_image].start_with?("/")
                          r[:main_image]
                        else
                          h = r[:main_image].include?("ytimg.com") ? 500 : cover_h
                          c = r[:main_image].include?("ytimg.com") ? "crop" : cover_crop
                          opt_img.call(r[:main_image], width: 1000, height: h, crop: c)
                        end
          social_src = [r[:main_image], r[:video_thumbnail_url], r[:social_image]].detect { |s| s && !s.strip.empty? }
          social_image = if social_src
                           w, h = r[:published_at] > cutoff ? [1200, 627] : [1000, 500]
                           opt_img.call(social_src, width: w, height: h, crop: "crop")
                         else
                           main_social
                         end

          tag_array = (r[:cached_tag_list] || "").split(", ")
          entry = {
            "type_of" => "article",
            "id" => r[:id],
            "title" => r[:title],
            "description" => r[:description],
            "readable_publish_date" => readable_date,
            "slug" => r[:slug],
            "path" => r[:path],
            "url" => article_url,
            "comments_count" => r[:comments_count],
            "public_reactions_count" => r[:public_reactions_count],
            "collection_id" => r[:collection_id],
            "published_timestamp" => published_ts,
            "language" => r[:language],
            "subforem_id" => r[:subforem_id],
            "ai_disclosure_level" => ai_keys[r[:ai_disclosure_idx]],
            "ai_disclosure_label" => labels[r[:ai_disclosure_idx]],
            "positive_reactions_count" => r[:public_reactions_count],
            "cover_image" => cover_image,
            "social_image" => social_image,
            "canonical_url" => canonical,
            "created_at" => r[:created_at]&.utc&.iso8601,
            "edited_at" => r[:edited_at]&.utc&.iso8601,
            "crossposted_at" => r[:crossposted_at]&.utc&.iso8601,
            "published_at" => r[:published_at]&.utc&.iso8601,
            "last_comment_at" => r[:last_comment_at]&.utc&.iso8601,
            "reading_time_minutes" => r[:reading_time]
          }
          entry["body_markdown"] = single_body_markdown if include_body_markdown
          entry["tag_list"] = tag_array
          entry["tags"] = r[:cached_tag_list]
          entry["user"] = {
            "name" => user[:name],
            "username" => user[:username],
            "twitter_username" => user[:twitter_username],
            "github_username" => user[:github_username],
            "user_id" => user[:id],
            "website_url" => user[:website_url],
            "profile_image" => user[:profile_image],
            "profile_image_90" => user[:profile_image_90]
          }
          if org
            entry["organization"] = {
              "name" => org[:name],
              "username" => org[:username],
              "slug" => org[:slug],
              "profile_image" => org[:profile_image],
              "profile_image_90" => org[:profile_image_90]
            }
          end
          matched = tag_array.lazy.filter_map { |tag| flare_tags.detect { |f| f[:match_name] == tag } }.first
          if matched && matched[:name]
            entry["flare_tag"] = {
              "name" => matched[:name],
              "bg_color_hex" => matched[:bg_color_hex],
              "text_color_hex" => matched[:text_color_hex]
            }
          end
          entry
        end

        json = JSON.generate(entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
        json = json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") if escape_html
        json
      end
    end

    it "handles empty, single-hit (string/nil markdown), multi-hit, and out-of-domain inputs",
       :aggregate_failures do
      cutoff_time = Time.utc(2026, 3, 1, 0, 0, 0)
      cfg = [2026, "https://dev.to/social.png", 420, "crop", false, 0, nil, "cdn-cgi", *ai_labels, true]
      expect(described_class.serialize_api_articles_search_json([], false, nil, [], [], [], [], cfg)).to eq("[]")
      expect(described_class.serialize_api_articles_search_json([], true, "md", [], [], [], [], cfg)).to be_nil

      user = {
        id: 1, name: "Ada", username: "ada", twitter_username: nil, github_username: nil,
        website_url: nil, profile_image: "https://u/640.png", profile_image_90: "https://u/90.png"
      }
      user_flat = [
        user[:id], user[:name], user[:username], user[:twitter_username], user[:github_username],
        user[:website_url], user[:profile_image], user[:profile_image_90]
      ]
      published_at = Time.at(1_772_409_600).utc
      row_hash = {
        id: 101, user_idx: 0, org_idx: -1, base_url_idx: 0, url_path: "/ada/p", collection_id: nil,
        title: "T", description: "D", main_image: nil, social_image: nil, video_thumbnail_url: nil,
        cached_tag_list: "ruby", slug: "p", path: "/ada/p", canonical_url: nil, comments_count: 1,
        public_reactions_count: 2, reading_time: 3, subforem_id: 1, language: "en", published: true,
        ai_disclosure_idx: 0, created_at: published_at, edited_at: nil, crossposted_at: nil,
        published_at: published_at, last_comment_at: nil
      }
      row = [
        101, 0, -1, 0, "/ada/p", nil, "T", "D", nil, nil, nil, "ruby", "p", "/ada/p", nil,
        1, 2, 3, 1, "en", true, 0, 1_772_409_600, nil, nil, 1_772_409_600, nil, true
      ]
      single = described_class.serialize_api_articles_search_json(
        row, true, "# Hello <Rust>", user_flat, [], [], ["https://dev.to"], cfg
      )
      expect(single).to eq(
        legacy_search_json.call(
          [row_hash], true, "# Hello <Rust>", [user], [], [], ["https://dev.to"], cfg, cutoff_time
        ),
      )

      single_nil_md = described_class.serialize_api_articles_search_json(
        row, true, nil, user_flat, [], [], ["https://dev.to"], cfg
      )
      expect(single_nil_md).to eq(
        legacy_search_json.call([row_hash], true, nil, [user], [], [], ["https://dev.to"], cfg, cutoff_time),
      )
      expect(single_nil_md).to include('"body_markdown":null')

      multi = described_class.serialize_api_articles_search_json(
        row + row, false, nil, user_flat, [], [], ["https://dev.to"], cfg
      )
      expect(multi).to eq(
        legacy_search_json.call([row_hash, row_hash], false, nil, [user], [], [], ["https://dev.to"], cfg, cutoff_time),
      )
      expect(multi).not_to include('"body_markdown"')
      expect(described_class.serialize_api_articles_search_json(
               row + row, true, "md", user_flat, [], [], ["https://dev.to"], cfg
             )).to be_nil
    end

    it "matches legacy search.json.jbuilder output byte-for-byte across 1,000 randomized inputs" do
      rng = Random.new(515_151)
      cutoff_time = Time.utc(2026, 3, 1, 0, 0, 0)
      base_urls = ["https://dev.to", "https://blog.custom.example"]
      tag_pool = %w[ruby rails rust discuss help watercooler webdev]
      bodies_md = [nil, "", "# Search Hit\n\nRust > Ruby & friends\u2028next", "```ruby\nputs 1\n```"]
      images = [nil, "", "https://cdn.example.com/a.png", "https://i.ytimg.com/vi/abc/hqdefault.jpg"]
      flare_tags = [
        { match_name: "discuss", name: "discuss", bg_color_hex: "#71EA8B", text_color_hex: "#FFFFFF" },
        { match_name: "help", name: nil, bg_color_hex: nil, text_color_hex: nil },
      ]
      flare_tags_flat = flare_tags.flat_map { |f| [f[:match_name], f[:name], f[:bg_color_hex], f[:text_color_hex]] }

      1_000.times do |i|
        users = Array.new(2) do |u|
          {
            id: 200 + (i * 2) + u,
            name: "Author <#{u}>",
            username: "author_#{u}",
            twitter_username: rng.rand(2).zero? ? "tw_#{u}" : nil,
            github_username: "gh_#{u}",
            website_url: rng.rand(2).zero? ? "https://example.com/#{u}" : nil,
            profile_image: "https://media.dev.to/640/#{u}.png",
            profile_image_90: "https://media.dev.to/90/#{u}.png"
          }
        end
        users_flat = users.flat_map do |u|
          [
            u[:id], u[:name], u[:username], u[:twitter_username], u[:github_username],
            u[:website_url], u[:profile_image], u[:profile_image_90]
          ]
        end
        orgs = [
          {
            name: "Forem", username: "forem", slug: "forem",
            profile_image: "https://o/640.png", profile_image_90: "https://o/90.png"
          },
        ]
        orgs_flat = orgs.flat_map { |o| [o[:name], o[:username], o[:slug], o[:profile_image], o[:profile_image_90]] }
        opt_mode = rng.rand(2)
        cfg = [
          rng.rand(2025..2027), "https://dev.to/default.png", [420, 500].sample(random: rng),
          %w[crop limit].sample(random: rng), rng.rand(4).zero?, opt_mode,
          opt_mode == 1 ? "media2.dev.to" : nil, "cdn-cgi", *ai_labels, rng.rand(2).zero?
        ]

        row_count = [0, 1, 1, 2, 3].sample(random: rng)
        rows = Array.new(row_count) do |idx|
          base_url_idx = rng.rand(0...base_urls.size)
          slug = "search-#{i}-#{idx}"
          path = "/author_#{idx % 2}/#{slug}"
          published_at = Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc
          raw_tags = if rng.rand(5).zero?
                       nil
                     else
                       Array.new(rng.rand(1..3)) { tag_pool.sample(random: rng) }.uniq.join(", ")
                     end
          {
            id: 5_000 + (i * 4) + idx,
            user_idx: idx % 2,
            org_idx: rng.rand(2).zero? ? 0 : -1,
            base_url_idx: base_url_idx,
            url_path: base_url_idx == 1 ? "/#{slug}" : path,
            collection_id: rng.rand(3).zero? ? rng.rand(1..50) : nil,
            title: "Hit #{idx} <script>&\"'",
            description: "Desc #{idx} 🚀",
            main_image: images.sample(random: rng),
            social_image: images.sample(random: rng),
            video_thumbnail_url: images.sample(random: rng),
            cached_tag_list: raw_tags,
            slug: slug,
            path: path,
            canonical_url: rng.rand(2).zero? ? " https://canon.example/#{idx} " : nil,
            comments_count: rng.rand(0..50),
            public_reactions_count: rng.rand(0..500),
            reading_time: rng.rand(1..15),
            subforem_id: rng.rand(2).zero? ? 1 : nil,
            language: %w[en fr].push(nil).sample(random: rng),
            published: true,
            ai_disclosure_idx: rng.rand(0..3),
            created_at: Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc,
            edited_at: rng.rand(2).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil,
            crossposted_at: rng.rand(4).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil,
            published_at: published_at,
            last_comment_at: rng.rand(2).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil
          }
        end

        articles_flat = rows.flat_map do |r|
          [
            r[:id], r[:user_idx], r[:org_idx], r[:base_url_idx], r[:url_path],
            r[:collection_id], r[:title], r[:description], r[:main_image], r[:social_image],
            r[:video_thumbnail_url], r[:cached_tag_list], r[:slug], r[:path], r[:canonical_url],
            r[:comments_count], r[:public_reactions_count], r[:reading_time], r[:subforem_id],
            r[:language], r[:published], r[:ai_disclosure_idx], r[:created_at]&.tv_sec,
            r[:edited_at]&.tv_sec, r[:crossposted_at]&.tv_sec, r[:published_at]&.tv_sec,
            r[:last_comment_at]&.tv_sec, r[:published_at] > cutoff_time
          ]
        end

        include_body_markdown = row_count == 1
        single_body_markdown = include_body_markdown ? bodies_md.sample(random: rng) : nil

        actual = described_class.serialize_api_articles_search_json(
          articles_flat, include_body_markdown, single_body_markdown,
          users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
        )
        expected = legacy_search_json.call(
          rows, include_body_markdown, single_body_markdown,
          users, orgs, flare_tags, base_urls, cfg, cutoff_time
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_articles_me_json" do
    let(:ai_labels) { ["Not disclosed", "Human written", "AI assisted", "Fully autonomous"] }

    it "returns nil on out-of-domain inputs and [] on empty", :aggregate_failures do
      cfg = [2026, "https://dev.to/social.png", 420, "crop", false, 0, nil, "cdn-cgi", *ai_labels, true]
      user_flat = [1, "Ada", "ada", nil, nil, nil, "https://u/640.png", "https://u/90.png"]
      expect(described_class.serialize_api_articles_me_json([], user_flat, [], [], ["https://dev.to"], cfg)).to eq("[]")
      expect(described_class.serialize_api_articles_me_json([1], user_flat, [], [], ["https://dev.to"], cfg)).to be_nil
      expect(described_class.serialize_api_articles_me_json([], [], [], [], ["https://dev.to"], cfg)).to be_nil
    end

    it "matches legacy me.json.jbuilder output byte-for-byte across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      base_urls = ["https://dev.to", "https://blog.custom.example"]
      tag_pool = %w[ruby rust discuss help webdev]
      flare_tags = [
        { match_name: "discuss", name: "discuss", bg_color_hex: "#71EA8B", text_color_hex: "#FFFFFF" },
      ]
      flare_tags_flat = flare_tags.flat_map { |f| [f[:match_name], f[:name], f[:bg_color_hex], f[:text_color_hex]] }

      1_000.times do |i|
        user = {
          id: 7, name: "Ada", username: "ada", twitter_username: "ada", github_username: "ada",
          website_url: "https://ada.example", profile_image: "https://u/640.png", profile_image_90: "https://u/90.png"
        }
        user_flat = [
          user[:id], user[:name], user[:username], user[:twitter_username], user[:github_username],
          user[:website_url], user[:profile_image], user[:profile_image_90]
        ]
        org = {
          name: "Forem", username: "forem", slug: "forem",
          profile_image: "https://o/640.png", profile_image_90: "https://o/90.png"
        }
        orgs_flat = [org[:name], org[:username], org[:slug], org[:profile_image], org[:profile_image_90]]
        escape_html = rng.rand(2).zero?
        cfg = [
          2026, "https://dev.to/default.png", 420, "crop", rng.rand(2).zero?, 0, nil, "cdn-cgi", *ai_labels, escape_html
        ]

        rows = Array.new(rng.rand(0..5)) do |idx|
          pub_state = [true, false, nil].sample(random: rng)
          pub_time = pub_state ? Time.at(rng.rand(1_700_000_000..1_795_000_000), rng.rand(0..999_999)).utc : nil
          cross_time = rng.rand(4).zero? ? Time.at(rng.rand(1_700_000_000..1_795_000_000)).utc : nil
          base_url_idx = rng.rand(0...base_urls.size)
          slug = "me-#{i}-#{idx}"
          path = "/ada/#{slug}"
          raw_tags = if rng.rand(3).zero?
                       nil
                     else
                       Array.new(rng.rand(1..3)) { tag_pool.sample(random: rng) }.uniq.join(", ")
                     end
          {
            id: (i * 10) + idx,
            org_idx: rng.rand(2).zero? ? 0 : -1,
            base_url_idx: base_url_idx,
            url_path: base_url_idx == 1 ? "/#{slug}" : path,
            title: "My Post #{idx} <ok>",
            description: "Desc & stuff",
            published: pub_state,
            published_at: pub_time,
            crossposted_at: cross_time,
            slug: slug,
            path: path,
            comments_count: rng.rand(0..20),
            public_reactions_count: rng.rand(0..100),
            page_views_count: rng.rand(0..50_000),
            body_markdown: rng.rand(4).zero? ? nil : "# Post #{idx}\n\nBody > all",
            main_image: rng.rand(2).zero? ? "https://img.example/#{idx}.png" : nil,
            cached_tag_list: raw_tags,
            canonical_url: rng.rand(2).zero? ? "https://canon.example/#{idx}" : nil,
            reading_time: rng.rand(1..10)
          }
        end

        articles_flat = rows.flat_map do |r|
          [
            r[:id], r[:org_idx], r[:base_url_idx], r[:url_path],
            r[:title], r[:description], r[:published],
            r[:published_at]&.tv_sec, r[:published_at] ? r[:published_at].tv_usec / 1000 : nil,
            r[:crossposted_at]&.tv_sec, r[:slug], r[:path], r[:comments_count],
            r[:public_reactions_count], r[:page_views_count], r[:body_markdown],
            r[:main_image], r[:cached_tag_list], r[:canonical_url], r[:reading_time]
          ]
        end

        expected_entries = rows.map do |r|
          base_url = base_urls[r[:base_url_idx]]
          article_url = Addressable::URI.parse(base_url).join(r[:url_path]).normalize.to_s
          displayable = r[:crossposted_at] || r[:published_at]
          tag_array = (r[:cached_tag_list] || "").split(", ")
          entry = {
            "type_of" => "article",
            "id" => r[:id],
            "title" => r[:title],
            "description" => r[:description],
            "published" => r[:published],
            "published_at" => r[:published_at]&.strftime("%Y-%m-%dT%H:%M:%S.%3NZ"),
            "slug" => r[:slug],
            "path" => r[:path],
            "url" => article_url,
            "comments_count" => r[:comments_count],
            "public_reactions_count" => r[:public_reactions_count],
            "page_views_count" => r[:page_views_count],
            "published_timestamp" => r[:published] && displayable ? displayable.utc.iso8601 : "",
            "body_markdown" => r[:body_markdown],
            "positive_reactions_count" => r[:public_reactions_count],
            "cover_image" => r[:main_image],
            "tag_list" => tag_array,
            "canonical_url" => r[:canonical_url] || article_url,
            "reading_time_minutes" => r[:reading_time],
            "user" => {
              "name" => user[:name], "username" => user[:username],
              "twitter_username" => user[:twitter_username], "github_username" => user[:github_username],
              "user_id" => user[:id], "website_url" => user[:website_url],
              "profile_image" => user[:profile_image], "profile_image_90" => user[:profile_image_90]
            }
          }
          if r[:org_idx] >= 0
            entry["organization"] = {
              "name" => org[:name], "username" => org[:username], "slug" => org[:slug],
              "profile_image" => org[:profile_image], "profile_image_90" => org[:profile_image_90]
            }
          end
          matched = tag_array.lazy.filter_map { |t| flare_tags.detect { |f| f[:match_name] == t } }.first
          if matched
            entry["flare_tag"] = {
              "name" => matched[:name], "bg_color_hex" => matched[:bg_color_hex],
              "text_color_hex" => matched[:text_color_hex]
            }
          end
          entry
        end
        expected = JSON.generate(expected_entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
        expected = expected.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") if escape_html

        actual = described_class.serialize_api_articles_me_json(
          articles_flat, user_flat, orgs_flat, flare_tags_flat, base_urls, cfg
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".format_json_float" do
    it "returns nil for non-finite, non-dyadic, scientific-notation, and non-Float inputs", :aggregate_failures do
      expect(described_class.format_json_float(Float::NAN)).to be_nil
      expect(described_class.format_json_float(Float::INFINITY)).to be_nil
      expect(described_class.format_json_float(-Float::INFINITY)).to be_nil
      expect(described_class.format_json_float(0.3)).to be_nil
      expect(described_class.format_json_float(-867_686_116_116_487.2)).to be_nil
      expect(described_class.format_json_float(1e-5)).to be_nil
      expect(described_class.format_json_float(-1e-7)).to be_nil
      expect(described_class.format_json_float(1e15)).to be_nil
      expect(described_class.format_json_float(-1e20)).to be_nil
      expect(described_class.format_json_float(1)).to be_nil
      expect(described_class.format_json_float("1.0")).to be_nil
      expect(described_class.format_json_float(nil)).to be_nil
    end

    it "matches Ruby Float#to_s byte-for-byte across boundary and 1,000 randomized floats" do
      rng = Random.new(424_242)
      boundaries = [0.0, -0.0, 1.0, -1.0, 0.5, -0.5, 1.25, -2.75, 0.0625, -0.125, 1e14, -1e14]
      boundaries.each do |val|
        expect(described_class.format_json_float(val)).to eq(val.to_s)
      end

      1_000.times do |i|
        sign = rng.rand(2).zero? ? 1.0 : -1.0
        val = if i.even?
                sign * rng.rand(0..999_999_999_999_999).to_f
              else
                sign * (rng.rand(1..10_000_000) / 16.0)
              end

        expect(described_class.format_json_float(val)).to eq(val.to_s), "iteration #{i} val=#{val.inspect}"
      end
    end
  end

  describe ".serialize_article_reactions_json" do
    let(:reaction_columns) do
      %w[id category reactable_id reactable_type user_id created_at updated_at points status]
    end

    it "returns nil on out-of-domain inputs (non-UTC time, scientific float, invalid types)", :aggregate_failures do
      counts = [{ category: "like", count: 1 }]
      non_utc = Time.new(2026, 1, 1, 0, 0, 0, "+02:00")
      plus_zero_non_utc = Time.new(2026, 1, 1, 0, 0, 0, "+00:00")
      utc = Time.utc(2026, 1, 1, 0, 0, 0)

      bad_time_row = [1, "like", 10, "Article", 7, non_utc, utc, 1.0, "valid"]
      expect(described_class.serialize_article_reactions_json(7, reaction_columns, [bad_time_row], counts)).to be_nil

      plus_zero_row = [1, "like", 10, "Article", 7, plus_zero_non_utc, utc, 1.0, "valid"]
      expect(described_class.serialize_article_reactions_json(7, reaction_columns, [plus_zero_row], counts)).to be_nil

      sci_float_row = [1, "like", 10, "Article", 7, utc, utc, 1e-7, "valid"]
      expect(described_class.serialize_article_reactions_json(7, reaction_columns, [sci_float_row], counts)).to be_nil

      short_row = [1, "like"]
      expect(described_class.serialize_article_reactions_json(7, reaction_columns, [short_row], counts)).to be_nil

      bad_counts = [{ category: "like", count: 1, extra: true }]
      expect(described_class.serialize_article_reactions_json(7, reaction_columns, [], bad_counts)).to be_nil
      expect(described_class.serialize_article_reactions_json("7", reaction_columns, [], counts)).to be_nil
      expect(described_class.serialize_article_reactions_json(7, [], [[]], counts)).to be_nil
    end

    it "matches legacy ActiveSupport JSON output byte-for-byte across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      categories = %w[like unicorn exploding_head raised_hands fire readinglist]
      statuses = ["valid", "confirmed", "archived", "invalid", "ok<>&\u2028\u2029"]

      1_000.times do |i|
        user_id = rng.rand(3).zero? ? nil : rng.rand(1..1_000_000)
        cols = i.even? ? reaction_columns : reaction_columns.shuffle(random: rng)
        cat_idx = cols.index("category")

        row_count = user_id.nil? ? 0 : rng.rand(0..6)
        rows = Array.new(row_count) do |idx|
          created = Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999_999), :usec).utc
          updated = Time.at(created.tv_sec + rng.rand(0..3600), rng.rand(0..999_999), :usec).utc
          values_by_col = {
            "id" => 10_000 + (i * 10) + idx,
            "category" => categories.sample(random: rng),
            "reactable_id" => rng.rand(1..500_000),
            "reactable_type" => "Article",
            "user_id" => user_id,
            "created_at" => created,
            "updated_at" => updated,
            "points" => [0.0, 1.0, -1.0, 2.5, 4.0, nil].sample(random: rng),
            "status" => statuses.sample(random: rng)
          }
          cols.map { |c| values_by_col[c] }
        end

        counts = categories.map do |cat|
          { category: cat, count: rng.rand(0..500) }
        end

        readinglist, public_rows = rows.partition { |r| r[cat_idx] == "readinglist" }
        legacy_reactions = (public_rows + readinglist).map { |r| cols.zip(r).to_h }
        expected = ActiveSupport::JSON.encode(
          current_user: { id: user_id },
          reactions: legacy_reactions,
          article_reaction_counts: counts,
        )

        actual = described_class.serialize_article_reactions_json(user_id, cols, rows, counts)
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".serialize_comment_reactions_json" do
    let(:reaction_columns) do
      %w[id category reactable_id reactable_type user_id created_at updated_at points status]
    end

    it "returns nil on out-of-domain inputs and handles empty arrays", :aggregate_failures do
      expect(described_class.serialize_comment_reactions_json(nil, reaction_columns, [], [])).to eq(
        '{"current_user":{"id":null},"reactions":[],"public_reaction_counts":[]}',
      )
      bad_hash = { "id" => 1 }
      expect(described_class.serialize_comment_reactions_json(1, reaction_columns, [bad_hash], [])).to be_nil
      expect(described_class.serialize_comment_reactions_json(1, reaction_columns, [], [[1, nil]])).to be_nil
      expect(described_class.serialize_comment_reactions_json(1, [], [[]], [])).to be_nil
    end

    it "matches legacy ActiveSupport JSON output byte-for-byte across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      categories = %w[like unicorn exploding_head raised_hands fire]

      1_000.times do |i|
        user_id = rng.rand(3).zero? ? nil : rng.rand(1..1_000_000)
        comment_count = rng.rand(0..15)
        comment_rows = Array.new(comment_count) do |idx|
          [50_000 + (i * 20) + idx, rng.rand(0..100)]
        end

        reaction_hashes = if user_id.nil? || comment_rows.empty?
                            []
                          else
                            Array.new(rng.rand(0..[comment_count, 5].min)) do |idx|
                              created = Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999_999), :usec).utc
                              updated = Time.at(created.tv_sec + rng.rand(0..600), rng.rand(0..999_999), :usec).utc
                              {
                                "id" => 90_000 + (i * 10) + idx,
                                "category" => categories.sample(random: rng),
                                "reactable_id" => comment_rows[idx][0],
                                "reactable_type" => "Comment",
                                "user_id" => user_id,
                                "created_at" => created,
                                "updated_at" => updated,
                                "points" => [1.0, 2.0, -1.0, 0.5].sample(random: rng),
                                "status" => "valid"
                              }
                            end
                          end

        expected = ActiveSupport::JSON.encode(
          current_user: { id: user_id },
          reactions: reaction_hashes,
          public_reaction_counts: comment_rows.map { |cid, count| { id: cid, count: count } },
        )

        actual = described_class.serialize_comment_reactions_json(
          user_id, reaction_columns, reaction_hashes, comment_rows
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".format_joined_at_date" do
    it "matches UTC strftime('%b %e, %Y') across edge cases and 1,000 randomized timestamps", :aggregate_failures do
      expect(described_class.format_joined_at_date(0)).to eq("Jan  1, 1970")
      expect(described_class.format_joined_at_date(-1)).to eq("Dec 31, 1969")
      expect(described_class.format_joined_at_date(1_709_208_000)).to eq("Feb 29, 2024")
      expect(described_class.format_joined_at_date(1_767_601_800)).to eq("Jan  5, 2026")
      expect(described_class.format_joined_at_date(1_795_546_800)).to eq("Nov 24, 2026")

      # Out-of-domain inputs return nil
      expect(described_class.format_joined_at_date(nil)).to be_nil
      expect(described_class.format_joined_at_date("1795546800")).to be_nil
      expect(described_class.format_joined_at_date(-30_610_224_001)).to be_nil # year 999
      expect(described_class.format_joined_at_date(253_402_300_800)).to be_nil # year 10000

      rng = Random.new(424_242)
      1_000.times do |i|
        secs = rng.rand(-2_208_988_800..4_102_444_800) # 1900..2100
        expected = Time.at(secs).utc.strftime("%b %e, %Y")
        expect(described_class.format_joined_at_date(secs)).to eq(expected), "iteration #{i} (secs=#{secs})"
      end
    end
  end

  describe ".serialize_api_user_json" do
    let(:legacy_serialize_api_user) do
      lambda do |fields, extended:, email:, badge_ids:, followers_count:|
        id, username, name, twitter_username, github_username, summary, location,
          website_url, created_at_sec, profile_image = fields
        payload = {
          "type_of" => "user",
          "id" => id,
          "username" => username,
          "name" => name,
          "twitter_username" => twitter_username,
          "github_username" => github_username
        }
        payload["email"] = email if extended
        payload["summary"] = summary
        payload["location"] = location
        payload["website_url"] = website_url
        payload["joined_at"] = Time.at(created_at_sec).utc.strftime("%b %e, %Y")
        payload["profile_image"] = profile_image
        payload["badge_ids"] = badge_ids || [] if extended
        payload["followers_count"] = followers_count unless followers_count.nil?
        ActiveSupport::JSON.encode(payload)
      end
    end

    it "returns nil for out-of-domain inputs", :aggregate_failures do
      valid_fields = [1, "u", "User", nil, nil, nil, nil, nil, 1_700_000_000, "https://example.com/a.png"]
      expect(described_class.serialize_api_user_json(nil)).to be_nil
      expect(described_class.serialize_api_user_json(valid_fields[0..8])).to be_nil
      expect(described_class.serialize_api_user_json([*valid_fields[0..7], nil, valid_fields[9]])).to be_nil
      expect(described_class.serialize_api_user_json([*valid_fields[0..7], 253_402_300_800, valid_fields[9]])).to be_nil
      expect(described_class.serialize_api_user_json(valid_fields, extended: true, badge_ids: ["bad"])).to be_nil
      expect(described_class.serialize_api_user_json(valid_fields, extended: true, followers_count: "10")).to be_nil
    end

    it "matches ActiveSupport::JSON / Jbuilder output bit-for-bit across 1,000 randomized users" do
      rng = Random.new(424_242)
      text_pool = [
        nil, "", "Alice", "Ada <Lovelace> & \"Co\"", "Line1\nLine2\t\\/",
        "日本語 🚀 \u2028\u2029", "https://example.com/a?x=1&y=2"
      ]

      1_000.times do |i|
        fields = [
          rng.rand(1..10_000_000),
          ["user_#{i}", "dev-#{i}", nil].sample(random: rng),
          text_pool.sample(random: rng),
          [nil, "tw_#{i}", "a&b"].sample(random: rng),
          [nil, "gh_#{i}", "<gh>"].sample(random: rng),
          text_pool.sample(random: rng),
          text_pool.sample(random: rng),
          [nil, "", "https://example.com/#{i}?a=1&b=2"].sample(random: rng),
          rng.rand(0..2_000_000_000),
          [nil, "https://cdn.example.com/img/#{i}.png"].sample(random: rng),
        ]
        extended = rng.rand(2).zero?
        email = extended ? [nil, "user#{i}@example.com", "a+b<c>@example.com"].sample(random: rng) : nil
        badge_ids = extended ? Array.new(rng.rand(0..6)) { rng.rand(1..500) } : nil
        followers_count = extended && rng.rand(2).zero? ? rng.rand(0..100_000) : nil

        actual = described_class.serialize_api_user_json(
          fields,
          extended: extended,
          email: email,
          badge_ids: badge_ids,
          followers_count: followers_count,
        )
        expected = legacy_serialize_api_user.call(
          fields,
          extended: extended,
          email: email,
          badge_ids: badge_ids,
          followers_count: followers_count,
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_users_json" do
    it "handles empty arrays, out-of-domain inputs, and 1,000 randomized batches", :aggregate_failures do
      expect(described_class.serialize_api_users_json([])).to eq("[]")
      expect(described_class.serialize_api_users_json(nil)).to be_nil
      expect(described_class.serialize_api_users_json([1, "u"])).to be_nil

      rng = Random.new(424_242)
      text_pool = [nil, "", "Bob <Dev> & Co", "🚀 Bio\nLine 2", "NYC"]

      1_000.times do |i|
        count = rng.rand(0..6)
        users_flat = []
        expected_hashes = Array.new(count) do |j|
          secs = rng.rand(0..2_000_000_000)
          row = [
            (i * 10) + j + 1,
            "member_#{i}_#{j}",
            text_pool.sample(random: rng),
            [nil, "tw#{j}"].sample(random: rng),
            [nil, "gh#{j}"].sample(random: rng),
            text_pool.sample(random: rng),
            text_pool.sample(random: rng),
            [nil, "https://member#{j}.dev"].sample(random: rng),
            secs,
            "https://cdn.example.com/u/#{j}.png",
          ]
          users_flat.concat(row)
          {
            "type_of" => "user",
            "id" => row[0],
            "username" => row[1],
            "name" => row[2],
            "twitter_username" => row[3],
            "github_username" => row[4],
            "summary" => row[5],
            "location" => row[6],
            "website_url" => row[7],
            "joined_at" => Time.at(secs).utc.strftime("%b %e, %Y"),
            "profile_image" => row[9]
          }
        end

        expect(described_class.serialize_api_users_json(users_flat))
          .to eq(ActiveSupport::JSON.encode(expected_hashes)), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_organization_json" do
    it "handles edge cases, out-of-domain inputs, and 1,000 randomized organizations", :aggregate_failures do
      expect(described_class.serialize_api_organization_json(nil)).to be_nil
      expect(described_class.serialize_api_organization_json([1, "org"])).to be_nil
      bad_year = [1, "org", "Org", nil, nil, nil, nil, nil, nil, nil, nil, 253_402_300_800, nil]
      expect(described_class.serialize_api_organization_json(bad_year)).to be_nil

      rng = Random.new(424_242)
      text_pool = [
        nil, "", "Forem & <Friends>", "Ruby, Rust\nPostgres",
        "日本語 🚀 \"Quoted\" \\/", "https://forem.com/?a=1&b=2"
      ]

      1_000.times do |i|
        created_at_sec = rng.rand(8).zero? ? nil : rng.rand(0..2_000_000_000)
        org_fields = [
          i + 1,
          "org_#{i}",
          text_pool.sample(random: rng),
          text_pool.sample(random: rng),
          [nil, "org_tw_#{i}"].sample(random: rng),
          [nil, "org_gh_#{i}"].sample(random: rng),
          [nil, "https://org#{i}.example.com"].sample(random: rng),
          text_pool.sample(random: rng),
          text_pool.sample(random: rng),
          text_pool.sample(random: rng),
          text_pool.sample(random: rng),
          created_at_sec,
          [nil, "https://cdn.example.com/org/#{i}.png"].sample(random: rng),
        ]

        expected = ActiveSupport::JSON.encode(
          "type_of" => "organization",
          "id" => org_fields[0],
          "username" => org_fields[1],
          "name" => org_fields[2],
          "summary" => org_fields[3],
          "twitter_username" => org_fields[4],
          "github_username" => org_fields[5],
          "url" => org_fields[6],
          "location" => org_fields[7],
          "tech_stack" => org_fields[8],
          "tag_line" => org_fields[9],
          "story" => org_fields[10],
          "joined_at" => created_at_sec ? Time.at(created_at_sec).utc.iso8601 : nil,
          "profile_image" => org_fields[12],
        )

        expect(described_class.serialize_api_organization_json(org_fields)).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".xml_escape_text" do
    it "matches Builder::XChar.encode across edge cases, CP1252, invalid XML chars, and 1,000 randomized strings",
       :aggregate_failures do
      require "builder"

      expect(described_class.xml_escape_text(nil)).to be_nil
      expect(described_class.xml_escape_text(123)).to be_nil
      expect(described_class.xml_escape_text((+"\xFF").force_encoding(Encoding::UTF_8))).to be_nil
      expect(described_class.xml_escape_text((+"caf\xE9").force_encoding(Encoding::ISO_8859_1))).to be_nil

      edge_cases = [
        "",
        "plain ASCII 123",
        "A & B < C > D \"quoted\" 'single'",
        "a\tb\nc\rd\x00e\x08f\x0Bg\x0Ch\x1Fi",
        (0x80..0x9F).map { |cp| cp.chr(Encoding::UTF_8) }.join,
        "nonchars: \uFFFE and \uFFFF end",
        "<p>Hello &amp; world! 🚀 — café 日本語</p>",
      ]
      edge_cases.each do |sample|
        expect(described_class.xml_escape_text(sample)).to eq(Builder::XChar.encode(sample))
      end

      rng = Random.new(424_242)
      alphabet = [
        "a", "Z", "0", " ", "&", "<", ">", "\"", "'", "\t", "\n", "\r",
        "\x00", "\x07", "\x0B", "\x1F",
        "\u0080", "\u0081", "\u0085", "\u0093", "\u0094", "\u0099", "\u009F",
        "\uFFFE", "\uFFFF", "é", "—", "🚀", "日", "<p>", "</p>", "&amp;"
      ]

      1_000.times do |i|
        sample = Array.new(rng.rand(0..40)) { alphabet.sample(random: rng) }.join
        expect(described_class.xml_escape_text(sample)).to eq(Builder::XChar.encode(sample)), "iteration #{i}"
      end
    end
  end

  describe ".xml_escape_attribute" do
    it "matches Builder::XmlMarkup#_escape_attribute across edge cases and 1,000 randomized strings",
       :aggregate_failures do
      require "builder"

      xml = Builder::XmlMarkup.new(indent: 2)
      expect(described_class.xml_escape_attribute(nil)).to be_nil
      expect(described_class.xml_escape_attribute((+"\xFF").force_encoding(Encoding::UTF_8))).to be_nil

      rng = Random.new(424_242)
      alphabet = [
        "https://dev.to/feed", "?a=1&b=2", "\"", "'", "<", ">", "\n", "\r", "\t",
        "\x00", "\u0080", "\u0094", "\uFFFE", "🚀", "café", " "
      ]

      1_000.times do |i|
        sample = Array.new(rng.rand(0..30)) { alphabet.sample(random: rng) }.join
        expected = xml.__send__(:_escape_attribute, sample)
        expect(described_class.xml_escape_attribute(sample)).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".format_rfc822_timestamp" do
    it "matches Ruby Time RFC 822 formatting across offsets, leap days, and 1,000 randomized timestamps",
       :aggregate_failures do
      expect(described_class.format_rfc822_timestamp(nil, 0)).to be_nil
      expect(described_class.format_rfc822_timestamp(0, 30)).to be_nil
      expect(described_class.format_rfc822_timestamp(0, 86_400)).to be_nil
      expect(described_class.format_rfc822_timestamp(0, -86_400)).to be_nil
      expect(described_class.format_rfc822_timestamp(-62_167_219_201, 0)).to be_nil
      expect(described_class.format_rfc822_timestamp(253_402_300_800, 0)).to be_nil

      rng = Random.new(424_242)
      offsets = [0, -18_000, -14_400, -19_800, 3_600, 19_800, 32_400, 50_400, -43_200]

      1_000.times do |i|
        epoch_secs = rng.rand(-1_000_000_000..2_500_000_000)
        offset = offsets.sample(random: rng)
        expected = Time.at(epoch_secs, in: offset).to_fs(:rfc822)
        expect(described_class.format_rfc822_timestamp(epoch_secs, offset)).to eq(expected), "iteration #{i}"
      end

      ["UTC", "Eastern Time (US & Canada)", "Chennai", "Kathmandu"].each do |zone_name|
        Time.use_zone(zone_name) do
          twz = Time.zone.at(1_795_553_448)
          expect(described_class.format_rfc822_timestamp(twz.tv_sec, twz.utc_offset)).to eq(twz.to_fs(:rfc822))
        end
      end
    end
  end

  describe ".serialize_rss_feed_xml" do
    def legacy_rss_feed_xml(channel, items)
      require "builder"

      xml = Builder::XmlMarkup.new(indent: 2)
      xml.instruct! :xml, version: "1.0"
      xml.rss(:version => "2.0",
              "xmlns:atom" => "http://www.w3.org/2005/Atom",
              "xmlns:dc" => "http://purl.org/dc/elements/1.1/") do
        xml.channel do
          xml.title channel[0]
          xml.description channel[1]
          xml.link channel[2]
          if channel[3]
            xml.image do
              xml.url channel[4]
              xml.title channel[5]
              xml.link channel[6]
            end
          end
          xml.tag! "atom:link", rel: "self", type: "application/rss+xml", href: channel[7]
          xml.language channel[8]
          items.each_slice(8) do |title, creator, pub_sec, pub_off, link, guid, desc, tag_list|
            xml.item do
              xml.title title
              xml.tag!("dc:creator", creator)
              xml.pubDate Time.at(pub_sec, in: pub_off).strftime("%a, %d %b %Y %H:%M:%S %z") if pub_sec
              xml.link link
              xml.guid guid
              xml.description desc
              (tag_list || "").split(", ").each do |tag_name|
                xml.category tag_name
              end
            end
          end
        end
      end
      xml.target!
    end

    it "matches Builder::XmlMarkup byte-for-byte across edge cases, out-of-domain inputs, and 1,000 randomized feeds",
       :aggregate_failures do
      expect(described_class.serialize_rss_feed_xml(nil, [])).to be_nil
      expect(described_class.serialize_rss_feed_xml([], [])).to be_nil
      valid_channel = ["Title", "Desc", "https://dev.to", false, nil, nil, nil, "https://dev.to/feed", "en"]
      expect(described_class.serialize_rss_feed_xml(valid_channel, ["bad"])).to be_nil
      # Out-of-domain offset defers to Ruby
      bad_item = ["T", "A", 0, 30, "https://dev.to/a", "https://dev.to/a", "<p>x</p>", "ruby"]
      expect(described_class.serialize_rss_feed_xml(valid_channel, bad_item)).to be_nil
      # Invalid UTF-8 defers to Ruby
      bad_utf8_item = [(+"\xFF").force_encoding(Encoding::UTF_8), "A", nil, nil, "u", "u", "", nil]
      expect(described_class.serialize_rss_feed_xml(valid_channel, bad_utf8_item)).to be_nil

      rng = Random.new(424_242)
      text_pool = [
        nil, "", "Rust & Ruby <3", "Quoted \"title\" 'here'",
        "<p>Body with &amp; <code>x < y</code> & \u0093quotes\u0094 🚀</p>",
        "Control\x00char\nline2\tindented",
        "日本語と café"
      ]
      tag_lists = [nil, "", ", ", ", , ", "ruby", "ruby, rails", "ruby, ", "ruby, , rails", ", ruby", "a&b, c<d"]
      offsets = [0, -18_000, 19_800, 32_400]

      1_000.times do |i|
        has_image = rng.rand(2).zero?
        channel = [
          text_pool.sample(random: rng),
          text_pool.sample(random: rng),
          "https://dev.to/feed_#{i}",
          has_image,
          has_image ? [nil, "https://dev.to/avatar_#{i}.png"].sample(random: rng) : nil,
          has_image ? text_pool.sample(random: rng) : nil,
          has_image ? "https://dev.to/user_#{i}" : nil,
          "https://dev.to/feed?page=#{i}&q=\"a\"\n",
          "en",
        ]

        items_flat = []
        rng.rand(0..12).times do |j|
          has_pub = rng.rand(5) != 0
          pub_sec = has_pub ? rng.rand(0..2_000_000_000) : nil
          pub_off = has_pub ? offsets.sample(random: rng) : nil
          link = "https://dev.to/u/post-#{i}-#{j}"
          items_flat.push(
            text_pool.sample(random: rng),
            text_pool.sample(random: rng),
            pub_sec,
            pub_off,
            link,
            link,
            text_pool.sample(random: rng),
            tag_lists.sample(random: rng),
          )
        end

        expected = legacy_rss_feed_xml(channel, items_flat)
        actual = described_class.serialize_rss_feed_xml(channel, items_flat)
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_tags_json" do
    def legacy_api_tags_json(tags_flat, escape_html:)
      entries = tags_flat.each_slice(5).map do |id, name, bg, fg, summary|
        {
          "id" => id,
          "name" => name,
          "bg_color_hex" => bg,
          "text_color_hex" => fg,
          "short_summary" => summary
        }
      end
      json = JSON.generate(entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
      escape_html ? json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") : json
    end

    it "returns nil for invalid inputs", :aggregate_failures do
      expect(described_class.serialize_api_tags_json("not_array")).to be_nil
      expect(described_class.serialize_api_tags_json([1, "a"])).to be_nil
      expect(described_class.serialize_api_tags_json(["bad_id", "a", nil, nil, nil])).to be_nil
    end

    it "matches legacy JSON byte-for-byte across 1,000 randomized tag payloads" do
      rng = Random.new(424_242)
      text_pool = [nil, "", "rust", "A <fast> & \"safe\" tag\nline", "🚀 日本語 \u2028\u2029", "#000000", "#fff"]

      1_000.times do |i|
        escape_html = i.even?
        flat = []
        rng.rand(0..15).times do |j|
          flat.push(
            (i * 100) + j + 1,
            text_pool.sample(random: rng),
            text_pool.sample(random: rng),
            text_pool.sample(random: rng),
            text_pool.sample(random: rng),
          )
        end

        expect(described_class.serialize_api_tags_json(flat, escape_html: escape_html))
          .to eq(legacy_api_tags_json(flat, escape_html: escape_html)), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_followed_tags_json" do
    def legacy_api_followed_tags_json(tags_flat, escape_html:)
      entries = tags_flat.each_slice(3).map do |id, name, points|
        { "id" => id, "name" => name, "points" => points }
      end
      json = JSON.generate(entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
      escape_html ? json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") : json
    end

    it "returns nil on out-of-domain floats and invalid inputs", :aggregate_failures do
      expect(described_class.serialize_api_followed_tags_json([1, "ruby", 0.3])).to be_nil
      expect(described_class.serialize_api_followed_tags_json([1, "ruby", Float::NAN])).to be_nil
      expect(described_class.serialize_api_followed_tags_json([1, "ruby", Float::INFINITY])).to be_nil
      expect(described_class.serialize_api_followed_tags_json([1, "ruby"])).to be_nil
    end

    it "matches legacy JSON byte-for-byte across 1,000 randomized followed-tag payloads" do
      rng = Random.new(424_242)
      names = [nil, "ruby", "c++", "a&b<tag>", "日本語"]
      points_pool = [nil, 0.0, 1.0, 1.5, -2.25, 0.0625, 100.0]

      1_000.times do |i|
        escape_html = i.even?
        flat = []
        rng.rand(0..15).times do |j|
          flat.push((i * 100) + j + 1, names.sample(random: rng), points_pool.sample(random: rng))
        end

        expect(described_class.serialize_api_followed_tags_json(flat, escape_html: escape_html))
          .to eq(legacy_api_followed_tags_json(flat, escape_html: escape_html)), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_followers_json" do
    def legacy_api_followers_json(followers_flat, escape_html:)
      entries = followers_flat.each_slice(7).map do |id, created_sec, user_id, name, path, username, profile_image|
        {
          "type_of" => "user_follower",
          "id" => id,
          "created_at" => created_sec ? Time.at(created_sec).utc.iso8601 : nil,
          "user_id" => user_id,
          "name" => name,
          "path" => "/#{path.delete_prefix('/')}",
          "username" => username || name,
          "profile_image" => profile_image
        }
      end
      json = JSON.generate(entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
      escape_html ? json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") : json
    end

    it "returns nil on missing path or out-of-range timestamps", :aggregate_failures do
      expect(described_class.serialize_api_followers_json([1, 1_700_000_000, 2, "A", nil, "a", nil])).to be_nil
      expect(described_class.serialize_api_followers_json([1, 999_999_999_999, 2, "A", "/a", "a", nil])).to be_nil
      expect(described_class.serialize_api_followers_json([1, 2])).to be_nil
    end

    it "matches legacy JSON byte-for-byte across 1,000 randomized follower payloads" do
      rng = Random.new(424_242)
      names = [nil, "Alice", "Bob <Dev> & Co", "🚀 Dev"]
      paths = ["/alice", "bob", "/u/1&2", ""]
      images = [nil, "https://cdn.example.com/a.png?w=60&h=60"]

      1_000.times do |i|
        escape_html = i.even?
        flat = []
        rng.rand(0..12).times do |j|
          created = rng.rand(4).zero? ? nil : rng.rand(0..2_000_000_000)
          flat.push(
            (i * 100) + j + 1,
            created,
            (i * 100) + j + 1000,
            names.sample(random: rng),
            paths.sample(random: rng),
            names.sample(random: rng),
            images.sample(random: rng),
          )
        end

        expect(described_class.serialize_api_followers_json(flat, escape_html: escape_html))
          .to eq(legacy_api_followers_json(flat, escape_html: escape_html)), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_podcast_episodes_json" do
    def legacy_api_podcast_episodes_json(episodes_flat, escape_html:)
      entries = episodes_flat.each_slice(7).map do |id, slug, title, ep_img, pod_title, pod_slug, pod_img|
        {
          "type_of" => "podcast_episodes",
          "class_name" => "PodcastEpisode",
          "id" => id,
          "path" => pod_slug ? "/#{pod_slug}/#{slug}" : nil,
          "title" => title,
          "image_url" => ep_img || pod_img,
          "podcast" => {
            "title" => pod_title,
            "slug" => pod_slug,
            "image_url" => pod_img
          }
        }
      end
      json = JSON.generate(entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
      escape_html ? json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") : json
    end

    it "matches legacy JSON byte-for-byte across 1,000 randomized podcast episode payloads" do
      rng = Random.new(424_242)
      strs = [nil, "ep-1", "My <Podcast> & Show", "日本語", "https://cdn.example.com/img.png?a=1&b=2"]

      1_000.times do |i|
        escape_html = i.even?
        flat = []
        rng.rand(0..12).times do |j|
          flat.push(
            (i * 100) + j + 1,
            strs.sample(random: rng),
            strs.sample(random: rng),
            strs.sample(random: rng),
            strs.sample(random: rng),
            strs.sample(random: rng),
            strs.sample(random: rng),
          )
        end

        expect(described_class.serialize_api_podcast_episodes_json(flat, escape_html: escape_html))
          .to eq(legacy_api_podcast_episodes_json(flat, escape_html: escape_html)), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_videos_json" do
    # Mirrors `Images::Optimizer.legacy_cloudflare`.
    def legacy_cloudflare_url(domain, directory, width, height, fit, img_src, src)
      template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
      options = { width: width, height: height, fit: fit, gravity: "auto" }
      options[:format] = "auto" unless img_src&.match?(/\.(gif|webp)(\?.*)?$/i)
      template.expand(domain: domain, directory: directory, options: options, src: src).to_s
    end

    # Mirrors `Article#legacy_video_duration_in_minutes`.
    def legacy_video_duration(seconds)
      parts = ActiveSupport::Duration.build(seconds.to_i).parts.reverse_merge(seconds: 0, minutes: 0, hours: 0)
      minutes_and_seconds = format("%<minutes>02d:%<seconds>02d", parts)
      parts[:hours] < 1 ? minutes_and_seconds : "#{parts[:hours]}:#{minutes_and_seconds}"
    end

    def legacy_api_videos_json(videos_flat, config)
      mode, domain, dir, escape_html = config
      entries = videos_flat.each_slice(9).map do |id, path, thumb, video, title, uid, dur, src_url, uname|
        cloud_url = if thumb.nil? || thumb.strip.empty?
                      nil
                    elsif mode == 1 && !thumb.start_with?("/") && thumb.exclude?("/agent_sessions/")
                      legacy_cloudflare_url(domain, dir, "880", "", "scale-down", thumb, thumb)
                    else
                      thumb
                    end
        {
          "type_of" => "video_article",
          "id" => id,
          "path" => path,
          "cloudinary_video_url" => cloud_url,
          "video" => video,
          "title" => title,
          "user_id" => uid,
          "video_duration_in_minutes" => legacy_video_duration(dur),
          "video_source_url" => src_url,
          "user" => { "name" => uname }
        }
      end
      json = JSON.generate(entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
      escape_html ? json.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") : json
    end

    it "returns nil for negative durations or invalid config", :aggregate_failures do
      cfg = [0, nil, "cdn-cgi", true]
      expect(described_class.serialize_api_videos_json([1, "/a", nil, "v", "t", 1, -5, nil, "u"], cfg)).to be_nil
      expect(described_class.serialize_api_videos_json([], [9, nil, "cdn-cgi", true])).to be_nil
      expect(described_class.serialize_api_videos_json([1], cfg)).to be_nil
    end

    it "truncates Float durations from the float column like Article#video_duration_in_minutes", :aggregate_failures do
      cfg = [0, nil, "cdn-cgi", false]
      row = [1, "/a/v", nil, "v", "t", 1, nil, nil, "u"]
      [0.0, 125.0, 125.9, 3725.0].each do |dur|
        flat = row.dup.tap { |r| r[6] = dur }
        expect(described_class.serialize_api_videos_json(flat, cfg)).to eq(legacy_api_videos_json(flat, cfg))
      end
      expect(described_class.serialize_api_videos_json(row.dup.tap { |r| r[6] = -5.0 }, cfg)).to be_nil
      expect(described_class.serialize_api_videos_json(row.dup.tap { |r| r[6] = Float::NAN }, cfg)).to be_nil
    end

    it "matches legacy JSON byte-for-byte across 1,000 randomized video payloads" do
      rng = Random.new(424_242)
      thumbs = [nil, "", "   ", "/local/thumb.png", "https://media.example.com/a.jpg", "https://media.example.com/a.gif"]
      texts = [nil, "Video <1> & Demo", "https://video.example.com/v.m3u8", "日本語"]

      1_000.times do |i|
        mode = i.even? ? 0 : 1
        escape_html = (i % 3) != 0
        cfg = [mode, mode == 1 ? "media2.dev.to" : nil, "dynamic", escape_html]
        flat = []
        rng.rand(0..10).times do |j|
          flat.push(
            (i * 100) + j + 1,
            "/user/vid-#{j}",
            thumbs.sample(random: rng),
            texts.sample(random: rng),
            texts.sample(random: rng),
            rng.rand(1..5000),
            [nil, rng.rand(0..10_000), rng.rand(0..10_000).to_f, rng.rand * 10_000].sample(random: rng),
            texts.sample(random: rng),
            texts.sample(random: rng),
          )
        end

        expect(described_class.serialize_api_videos_json(flat, cfg))
          .to eq(legacy_api_videos_json(flat, cfg)), "iteration #{i}"
      end
    end
  end

  describe ".serialize_api_readinglist_json" do
    it "returns nil on mismatched lengths or out-of-bounds indices", :aggregate_failures do
      cfg = [2026, "https://dev.to/social.png", 420, "crop", false, 0, nil, "cdn-cgi",
             "Not disclosed", "No AI", "Some AI", "Fully autonomous", true]
      expect(described_class.serialize_api_readinglist_json([1, "valid", 1_700_000_000], [], [], [], [], cfg)).to be_nil
      expect(described_class.serialize_api_readinglist_json([1, "valid"], [], [], [], [], cfg)).to be_nil
    end

    it "matches legacy JSON byte-for-byte across 1,000 randomized readinglist payloads" do
      rng = Random.new(424_242)
      statuses = %w[valid confirmed]
      tag_lists = [nil, "", "rust, ruby", "webdev, <tag>"]
      ai_keys = %w[not_disclosed no_ai some_ai fully_autonomous]
      ai_labels = ["Not disclosed", "No AI", "Some AI", "Fully autonomous"]

      1_000.times do |i|
        escape_html = i.even?
        cfg = [
          2026, "https://dev.to/social.png", 420, "crop", false, 0, nil, "cdn-cgi",
          *ai_labels, escape_html
        ]
        users_flat = [42, "Alice <Dev>", "alice", "alice_tw", "alice_gh", "https://alice.dev",
                      "https://cdn.example.com/a640.png", "https://cdn.example.com/a90.png"]
        orgs_flat = ["Forem & Co", "forem", "forem",
                     "https://cdn.example.com/o640.png", "https://cdn.example.com/o90.png"]
        base_urls = ["https://dev.to"]

        reactions_flat = []
        articles_flat = []
        expected_entries = []

        rng.rand(0..8).times do |j|
          rx_id = (i * 100) + j + 1
          rx_status = statuses.sample(random: rng)
          rx_created = rng.rand(1_600_000_000..1_790_000_000)
          art_id = rx_id + 10_000
          org_idx = rng.rand(2).zero? ? 0 : -1
          ai_idx = rng.rand(0..3)
          tags = tag_lists.sample(random: rng)
          pub_sec = rng.rand(1_700_000_000..1_790_000_000)
          path = "/alice/post-#{art_id}"
          url = "https://dev.to#{path}"

          reactions_flat.push(rx_id, rx_status, rx_created)
          articles_flat.push(
            art_id, 0, org_idx, 0, path,
            nil, "Post <#{art_id}>", "Desc & #{art_id}", nil, nil, nil,
            tags, "post-#{art_id}", path, nil, j, j * 2,
            3, 1, "en", true, ai_idx,
            pub_sec, nil, nil, pub_sec, pub_sec, false
          )

          article_hash = {
            "type_of" => "article",
            "id" => art_id,
            "title" => "Post <#{art_id}>",
            "description" => "Desc & #{art_id}",
            "readable_publish_date" => Time.at(pub_sec).utc.then do |t|
              t.year == 2026 ? t.strftime("%b %-e") : t.strftime("%b %-d '%y")
            end,
            "slug" => "post-#{art_id}",
            "path" => path,
            "url" => url,
            "comments_count" => j,
            "public_reactions_count" => j * 2,
            "collection_id" => nil,
            "published_timestamp" => Time.at(pub_sec).utc.iso8601,
            "language" => "en",
            "subforem_id" => 1,
            "ai_disclosure_level" => ai_keys[ai_idx],
            "ai_disclosure_label" => ai_labels[ai_idx],
            "positive_reactions_count" => j * 2,
            "cover_image" => nil,
            "social_image" => "https://dev.to/social.png",
            "canonical_url" => url,
            "created_at" => Time.at(pub_sec).utc.iso8601,
            "edited_at" => nil,
            "crossposted_at" => nil,
            "published_at" => Time.at(pub_sec).utc.iso8601,
            "last_comment_at" => Time.at(pub_sec).utc.iso8601,
            "reading_time_minutes" => 3,
            "tags" => tags,
            "user" => {
              "name" => "Alice <Dev>",
              "username" => "alice",
              "twitter_username" => "alice_tw",
              "github_username" => "alice_gh",
              "user_id" => 42,
              "website_url" => "https://alice.dev",
              "profile_image" => "https://cdn.example.com/a640.png",
              "profile_image_90" => "https://cdn.example.com/a90.png"
            }
          }
          if org_idx >= 0
            article_hash["organization"] = {
              "name" => "Forem & Co",
              "username" => "forem",
              "slug" => "forem",
              "profile_image" => "https://cdn.example.com/o640.png",
              "profile_image_90" => "https://cdn.example.com/o90.png"
            }
          end

          expected_entries << {
            "type_of" => "readinglist",
            "id" => rx_id,
            "status" => rx_status,
            "created_at" => Time.at(rx_created).utc.iso8601,
            "article" => article_hash
          }
        end

        expected = JSON.generate(expected_entries).gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
        expected = expected.gsub(">", "\\u003e").gsub("<", "\\u003c").gsub("&", "\\u0026") if escape_html

        actual = described_class.serialize_api_readinglist_json(
          reactions_flat, articles_flat, users_flat, orgs_flat, base_urls, cfg
        )
        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".prefix_all_images" do
    let(:legacy_cloudflare_url) do
      lambda do |domain, directory, width, img_src|
        template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
        options = { width: width, height: nil, fit: "scale-down", gravity: "auto" }
        options[:format] = "auto" unless img_src&.match?(/\.(gif|webp)(\?.*)?$/i)
        template.expand(domain: domain, directory: directory, options: options, src: img_src).to_s
      end
    end

    let(:legacy_prefix_all_images) do
      giphy_hosts = %w[media.giphy.com i.giphy.com]
      lambda do |html, width:, app_host:, asset_host:, cloudflare_domain:, cloudflare_directory:|
        doc = Nokogiri::HTML.fragment(html)
        doc.css("img").each do |img|
          src = img.attr("src")
          next unless src

          uri = URI(src)
          allowed = (uri.host.nil? && uri.path.to_s.start_with?("/")) ||
            (app_host && uri.host == app_host) ||
            (asset_host && uri.host == asset_host) ||
            (uri.scheme == "https" && uri.host == "camo.githubusercontent.com") ||
            (uri.scheme == "https" && uri.host == "github.com" && File.basename(uri.path) == "badge.svg")
          next if allowed
          next if img["data-ignore-prefix"] == "true"

          img["loading"] = "lazy"
          is_giphy = uri.scheme == "https" && uri.userinfo.nil? && uri.fragment.nil? && uri.query.nil? &&
            giphy_hosts.include?(uri.host) && uri.port == 443 && uri.path.end_with?(".gif")
          img["src"] = if is_giphy
                         src.gsub("https://media.", "https://i.")
                       elsif src.include?("/agent_sessions/") || cloudflare_domain.nil?
                         src.gsub(",", "%2C")
                       else
                         legacy_cloudflare_url.call(cloudflare_domain, cloudflare_directory, width, src)
                           .gsub(",", "%2C")
                       end
        end
        doc.to_html
      end
    end

    it "returns nil on out-of-domain inputs and handles empty strings", :aggregate_failures do
      expect(described_class.prefix_all_images("")).to eq("")
      expect(described_class.prefix_all_images(nil)).to be_nil
      expect(described_class.prefix_all_images("<p><img src=\"https://example.com/bad url.png\"></p>")).to be_nil
      expect(described_class.prefix_all_images("<p><img src=\"https://example.com/a.png#one#two\"></p>")).to be_nil
      expect(described_class.prefix_all_images("<p><img src=\"/assets/a.png#one#two\"></p>")).to be_nil
      expect(
        described_class.prefix_all_images(
          "<p><img src=\"https://example.com/a%ZZ.png\" data-ignore-prefix=\"true\"></p>",
        ),
      ).to be_nil
      expect(
        described_class.prefix_all_images(
          "<p><img src=\"https://media2.dev.to/dynamic/image/width=880/https://example.com/a.png\"></p>",
          cloudflare_domain: "media2.dev.to",
          cloudflare_directory: "dynamic",
        ),
      ).to be_nil
      expect(described_class.prefix_all_images("<P><IMG SRC=\"https://example.com/a.png\"></P>")).to be_nil
    end

    it "matches Nokogiri::HTML.fragment output bit-for-bit across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      urls = [
        "https://example.com/photo.jpg",
        "https://example.com/anim.gif",
        "https://example.com/pic.webp?v=1&amp;size=2",
        "https://example.com/path,with,commas.png",
        "https://media.giphy.com/media/abc123/giphy.gif",
        "https://i.giphy.com/media/xyz/giphy.gif",
        "https://dev.to/uploads/first-party.png",
        "https://assets.dev.to/logo.png",
        "https://camo.githubusercontent.com/abcdef",
        "https://github.com/forem/forem/actions/workflows/ci.yml/badge.svg",
        "/assets/local.png",
        "https://cdn.example.com/agent_sessions/123/shot.png",
      ]

      1_000.times do |i|
        use_cf = rng.rand(2).zero?
        cf_domain = use_cf ? "media2.dev.to" : nil
        cf_dir = use_cf ? "dynamic" : "cdn-cgi"
        width = [800, 880, 1000].sample(random: rng)
        img_count = rng.rand(1..3)
        parts = Array.new(img_count) do
          url = urls.sample(random: rng)
          attrs = []
          attrs << "alt=\"pic #{rng.rand(10)}\"" if rng.rand(2).zero?
          attrs << "src=\"#{url}\""
          attrs << "data-ignore-prefix=\"true\"" if rng.rand(6).zero?
          attrs << "loading=\"eager\"" if rng.rand(5).zero?
          attrs << "loading=\"lazy\"" if rng.rand(5).zero? && attrs.none? { |a| a.start_with?("loading=") }
          "<p><img #{attrs.join(' ')}></p>"
        end
        html = parts.join("\n")

        actual = described_class.prefix_all_images(
          html,
          width: width,
          app_host: "dev.to",
          asset_host: "assets.dev.to",
          cloudflare_domain: cf_domain,
          cloudflare_directory: cf_dir,
        )
        expected = legacy_prefix_all_images.call(
          html,
          width: width,
          app_host: "dev.to",
          asset_host: "assets.dev.to",
          cloudflare_domain: cf_domain,
          cloudflare_directory: cf_dir,
        )
        expect(actual).to eq(expected), "iteration #{i}: html=#{html.inspect}"
      end
    end
  end

  describe ".transform_markdown_alerts" do
    let(:labels) { %w[Note Tip Important Warning Caution] }
    let(:alert_token_re) { /\A\[!(note|tip|important|warning|caution)\](?=\s|\z)\s*/i }
    let(:legacy_transform_markdown_alerts) do
      lambda do |html, alert_labels|
        type_map = %w[note tip important warning caution].zip(alert_labels).to_h
        blank_node = lambda do |node|
          (node.text? && node.content.strip == "") || (node.element? && node.name == "br")
        end
        doc = Nokogiri::HTML.fragment(html)
        doc.css("blockquote").each do |bq|
          first = bq.element_children.first
          next unless first&.name == "p"

          leading = first.children.first
          next unless leading&.text?

          match = leading.content.match(alert_token_re)
          next unless match

          alert_type = match[1].downcase
          leading.content = leading.content.sub(alert_token_re, "")
          while (l = first.children.first) && blank_node.call(l)
            l.remove
          end
          first.remove if first.children.all? { |c| blank_node.call(c) }
          bq["data-alert"] = alert_type
          lbl = Nokogiri::XML::Node.new("p", doc)
          lbl["data-alert-label"] = alert_type
          lbl.content = type_map[alert_type]
          bq.prepend_child(lbl)
        end
        doc.to_html
      end
    end

    it "returns nil on out-of-domain inputs and handles empty strings", :aggregate_failures do
      expect(described_class.transform_markdown_alerts("", labels)).to eq("")
      expect(described_class.transform_markdown_alerts(nil, labels)).to be_nil
      expect(described_class.transform_markdown_alerts("<blockquote><p>[!TIP] x</p></blockquote>", %w[Only])).to be_nil
      expect(
        described_class.transform_markdown_alerts(
          "<blockquote data-alert=\"tip\"><p>[!TIP] x</p></blockquote>", labels
        ),
      ).to be_nil
      expect(
        described_class.transform_markdown_alerts("<blockquote><p>&#91;!TIP] x</p></blockquote>", labels),
      ).to be_nil
      attributed_br = "<blockquote><p>[!TIP]<br class=\"spacer\">Body</p></blockquote>"
      expect(described_class.transform_markdown_alerts(attributed_br, labels))
        .to eq(legacy_transform_markdown_alerts.call(attributed_br, labels))
    end

    it "matches Nokogiri::HTML.fragment output bit-for-bit across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      tokens = ["[!NOTE]", "[!tip]", "[!Important]", "[!WARNING]", "[!CAUTION]", "[!UNKNOWN]", "[!NOTE]worthy", "Plain"]
      bodies = ["Body text.", "Multi\nline body.", "<code>inline</code> text", "<strong>bold</strong>", ""]

      1_000.times do |i|
        token = tokens.sample(random: rng)
        body = bodies.sample(random: rng)
        sep = [" ", "\n", "<br>", "<br>\n"].sample(random: rng)
        p_inner = body.empty? ? token : "#{token}#{sep}#{body}"
        extra_p = rng.rand(3).zero? ? "\n<p>Second paragraph.</p>" : ""
        html = case rng.rand(4)
               when 0
                 "<blockquote><p>#{p_inner}</p></blockquote>"
               when 1
                 "<blockquote>\n<p>#{p_inner}</p>#{extra_p}\n</blockquote>"
               when 2
                 "<blockquote><blockquote><p>#{p_inner}</p></blockquote></blockquote>"
               else
                 "<p>Before</p>\n<blockquote>\n<p>#{p_inner}</p>\n</blockquote>\n<p>After</p>"
               end

        actual = described_class.transform_markdown_alerts(html, labels)
        expected = legacy_transform_markdown_alerts.call(html, labels)
        expect(actual).to eq(expected), "iteration #{i}: html=#{html.inspect}"
      end
    end
  end

  describe ".wrap_all_figures_with_tags" do
    let(:legacy_wrap_all_figures_with_tags) do
      lambda do |html|
        doc = Nokogiri::HTML(html)
        doc.xpath("//figcaption").each do |caption|
          next if caption.parent.name == "figure"
          next unless caption.previous_element

          fig = doc.create_element("figure")
          prev = caption.previous_element
          prev.replace(fig) << prev << caption
        end
        body = doc.at_css("body")
        body ? body.inner_html : doc.to_html
      end
    end

    it "returns nil on out-of-domain inputs and handles empty strings", :aggregate_failures do
      expect(described_class.wrap_all_figures_with_tags("")).to eq("")
      expect(described_class.wrap_all_figures_with_tags(nil)).to be_nil
      expect(described_class.wrap_all_figures_with_tags("<p>Hi</p>text<figcaption>Cap</figcaption>")).to be_nil
      expect(described_class.wrap_all_figures_with_tags("<P>Hi</P><FIGCAPTION>Cap</FIGCAPTION>")).to be_nil
    end

    it "matches Nokogiri::HTML output bit-for-bit across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      prev_blocks = [
        "<p>Statement</p>",
        "<p><img src=\"https://example.com/a.png\"></p>",
        "<div>Box</div>",
      ]

      1_000.times do |i|
        prev_block = prev_blocks.sample(random: rng)
        ws = ["", "\n"].sample(random: rng)
        caption = "<figcaption>Caption #{i}</figcaption>"
        html = case rng.rand(5)
               when 0
                 "<p>Intro</p>#{prev_block}#{ws}#{caption}"
               when 1
                 "#{prev_block}#{ws}#{caption}"
               when 2
                 "<figure>#{prev_block}\n#{caption}</figure>"
               when 3
                 caption
               else
                 "#{prev_block}#{ws}#{caption}\n<p>After</p>"
               end

        actual = described_class.wrap_all_figures_with_tags(html)
        expected = legacy_wrap_all_figures_with_tags.call(html)
        expect(actual).to eq(expected), "iteration #{i}: html=#{html.inspect}"
      end
    end
  end

  describe ".postprocess_rendered_html (full fused pipeline with images, alerts, and figures)" do
    it "matches sequential native primitives + normalize_document across 1,000 randomized articles" do
      rng = Random.new(424_242)
      labels = %w[Note Tip Important Warning Caution]
      prefix_cfg = ["800", "dev.to", "assets.dev.to", "media2.dev.to", "dynamic"]
      alert_types = %w[NOTE TIP IMPORTANT WARNING CAUTION]
      img_urls = [
        "https://example.com/a.png",
        "https://media.giphy.com/media/abc/giphy.gif",
        "https://dev.to/local.png",
      ]

      1_000.times do |i|
        blocks = []
        blocks << "<p>Hello @alice <a href=\"https://github.com/forem\">link</a></p>"
        if rng.rand(2).zero?
          blocks << "<p><img src=\"#{img_urls.sample(random: rng)}\" alt=\"img #{i}\"></p>"
          blocks << "<figcaption>Cap #{i}</figcaption>" if rng.rand(2).zero?
        end
        if rng.rand(2).zero?
          blocks << "<blockquote>\n<p>[!#{alert_types.sample(random: rng)}]\nAlert body #{i}.</p>\n</blockquote>"
        end
        html = blocks.join("\n")

        actual = described_class.postprocess_rendered_html(
          html,
          app_domain: "dev.to",
          fullscreen_action_html: "",
          existing_usernames: ["alice"],
          base_url: "https://dev.to",
          run_target_blank: true,
          normalize_document: true,
          prefix_images_config: prefix_cfg,
          alert_labels: labels,
        )

        step = described_class.add_target_blank_to_outbound_links(html, "dev.to")
        step = described_class.prefix_all_images(
          step,
          width: "800",
          app_host: "dev.to",
          asset_host: "assets.dev.to",
          cloudflare_domain: "media2.dev.to",
          cloudflare_directory: "dynamic",
        )
        step = described_class.wrap_all_images_in_links(step)
        step = described_class.transform_markdown_alerts(step, labels)
        step = described_class.remove_empty_paragraphs(step)
        step = described_class.wrap_all_figures_with_tags(step)
        step = described_class.wrap_mentions_with_links(step, ["alice"], "https://dev.to")
        expected = "#{step}\n"

        expect(actual).to eq(expected), "iteration #{i}"
      end
    end
  end

  describe ".billboard_prepare_shadow_inner_html and .billboard_wrap_shadow_dom" do
    let(:script_mime) { "application/x-forem-billboard-script" }
    let(:exec_regex) do
      %r{\A\s*(?:text/javascript|application/javascript|text/ecmascript|application/ecmascript|module)\s*(?:;.*)?\z}ix
    end

    def legacy_prepare_shadow_inner_html(raw_html)
      return "" if raw_html.blank?

      fragment = Nokogiri::HTML5.fragment(raw_html)
      fragment.css("base").remove
      fragment.css("meta[http-equiv]").each do |meta|
        meta.remove if meta["http-equiv"].to_s.strip.casecmp?("refresh")
      end
      fragment.css("script").each do |script|
        original_type = script["type"].to_s.strip
        next if original_type.present? && !exec_regex.match?(original_type)

        script["data-original-type"] = original_type if original_type.present?
        script["type"] = script_mime
        script["data-billboard-script"] = "true"
        next if script["src"].blank?

        script["data-billboard-script-src"] = script["src"]
        script.remove_attribute("src")
      end
      fragment.to_html
    end

    def legacy_wrap_shadow_dom(raw_html, billboard_id, template, base_styles, bootstrap_script)
      prepared = legacy_prepare_shadow_inner_html(raw_html)
      escaped_id = ERB::Util.html_escape(billboard_id.to_s)
      escaped_template = ERB::Util.html_escape(template.to_s)
      %(<div class="billboard-shadow-host" data-billboard-shadow-host="true" data-billboard-id="#{escaped_id}" ) +
        %(data-billboard-template="#{escaped_template}"><template shadowrootmode="open">) +
        %(<style data-billboard-base-styles="true">#{base_styles}</style>) +
        %(<div class="billboard-shadow-body">#{prepared}</div></template></div>) +
        %(<script data-billboard-shadow-bootstrap="true">#{bootstrap_script}</script>)
    end

    it "defers to nil on stray template tags, unbalanced markup, and tables, and matches script edge cases" do
      expect(
        described_class.billboard_prepare_shadow_inner_html("<div>Safe</template><div>More", script_mime),
      ).to be_nil
      expect(described_class.billboard_prepare_shadow_inner_html("<div>Unclosed", script_mime)).to be_nil
      expect(
        described_class.billboard_prepare_shadow_inner_html("<table><tr><td>x</td></tr></table>", script_mime),
      ).to be_nil
      expect(described_class.billboard_prepare_shadow_inner_html("<p><div>Nested</div></p>", script_mime)).to be_nil

      [
        "<script type=\"module; note=first\nsecond\">window.x = 1;</script>",
        '<script src="&nbsp;"></script>',
        '<script src="https://cdn.example.com/a.js?x=1&amp;y=2"></script>',
      ].each do |edge_html|
        actual = described_class.billboard_prepare_shadow_inner_html(edge_html, script_mime)
        expect(actual).to eq(legacy_prepare_shadow_inner_html(edge_html)), edge_html.inspect
      end
    end

    it "matches Nokogiri::HTML5.fragment across 1,000 randomized billboard payloads" do
      rng = Random.new(424_242)
      snippets = [
        "<style>h1 { color: red; } a > span { font-weight: bold; }</style>",
        '<div class="promo"><h1>Hello &amp; Welcome</h1><p>Check a &lt; b &gt; c</p></div>',
        '<base href="https://evil.example.com/">',
        '<meta http-equiv=" Refresh " content="0;url=https://evil.example.com/">',
        '<meta name="author" content="DEV">',
        "<script>if (1 < 2 && 3 > 1) { window.x = 1; }</script>",
        '<script type="text/javascript">window.y = 2;</script>',
        '<script type="module">export const z = 3;</script>',
        '<script src="https://cdn.example.com/widget.js" defer></script>',
        '<script type="application/json" id="cfg">{"ok":true}</script>',
        '<img src="https://cdn.example.com/banner.png" alt="Banner" />',
        '<a href="https://example.com?a=1&amp;b=2" target="_blank">CTA &nbsp; Now</a>',
        "<!-- promo comment -->",
      ]

      1_000.times do |i|
        count = rng.rand(1..5)
        raw_html = Array.new(count) { snippets[rng.rand(snippets.size)] }.join("\n")
        bb_id = (i % 7).zero? ? "#{i}&<>\"'" : i.to_s
        template = %w[authorship_box plain inline_cta].sample(random: rng)

        actual = described_class.billboard_wrap_shadow_dom(
          raw_html, bb_id, template, "@layer { :host { display: block; } }", "console.log(1);", script_mime
        )
        expected = legacy_wrap_shadow_dom(
          raw_html, bb_id, template, "@layer { :host { display: block; } }", "console.log(1);"
        )

        expect(actual).to eq(expected), "iteration #{i}: #{raw_html.inspect}"
      end
    end
  end

  describe ".billboard_append_bb_param" do
    def legacy_with_bb_param(html, id)
      return html if html.strip.empty?

      full_html = "<html><head></head><body>#{html}</body></html>"
      doc = Nokogiri::HTML(full_html)
      doc.css("a").each do |link|
        href = link["href"]
        next unless href && !href.strip.empty? && href.start_with?("http", "/")

        begin
          uri = URI.parse(href)
        rescue URI::InvalidURIError
          next
        end
        existing_params = URI.decode_www_form(uri.query || "")
        bb_param_index = existing_params.find_index { |param| param[0] == "bb" }
        if bb_param_index
          existing_params[bb_param_index][1] = id.to_s
        else
          existing_params << ["bb", id.to_s]
        end
        uri.query = URI.encode_www_form(existing_params)
        link["href"] = uri.to_s
      end
      modified_html = doc.at("body").inner_html
      modified_html.gsub!(/href="([^"]*)&amp;([^"]*)"/, 'href="\1&\2"')
      modified_html
    end

    it "defers to nil on bare top-level text, percent-encoded query params, ports, plus IDs, and HTML4 entities" do
      expect(described_class.billboard_append_bb_param("bare text", "42")).to be_nil
      expect(
        described_class.billboard_append_bb_param('<p><a href="https://example.com?q=a%20b">x</a></p>', "42"),
      ).to be_nil
      expect(
        described_class.billboard_append_bb_param('<p><a href="https://example.com:443/offer">x</a></p>', "42"),
      ).to be_nil
      expect(described_class.billboard_append_bb_param('<p><a href="/offer">x</a></p>', "A+B")).to be_nil
      expect(
        described_class.billboard_append_bb_param('<p><a href="/x" title="a&quot;b">link</a></p>', "42"),
      ).to be_nil
      expect(described_class.billboard_append_bb_param('<p>a&nbsp;b <a href="/x">link</a></p>', "42")).to be_nil
    end

    it "matches Nokogiri::HTML + URI across 1,000 randomized billboard HTML snippets" do
      rng = Random.new(424_242)
      links = [
        '<a href="https://example.com">One</a>',
        "<a href='https://example.com?bb=123'>Two</a>",
        "<a href='https://example.com?foo=bar'>Three</a>",
        '<a href="https://example.com?foo=bar&amp;baz=1">Four</a>',
        '<a href="https://example.com/path?a=1#frag">Five</a>',
        "<a href='mailto:test@example.com'>Mail</a>",
        '<a href="/articles/123?bb=9&amp;x=2">Rel</a>',
        '<a href="#section">Anchor</a>',
        '<img src="https://cdn.example.com/a.png" alt="pic" />',
      ]

      1_000.times do |i|
        parts = Array.new(rng.rand(1..4)) { links[rng.rand(links.size)] }
        html = "<p>Intro #{i} #{parts.join(' ')} outro.</p>"
        bb_id = (i + 1).to_s

        actual = described_class.billboard_append_bb_param(html, bb_id)
        expected = legacy_with_bb_param(html, bb_id)

        expect(actual).to eq(expected), "iteration #{i}: #{html.inspect}"
      end
    end

    it "replays libxml2 formatting newlines around block-level elements" do
      html = '<style>.billyb { color: red }</style><div class="billyb">This is a raw div ' \
             '<a href="https://example.com">hello</a></div>'

      expect(described_class.billboard_append_bb_param(html, "50")).to eq(legacy_with_bb_param(html, "50"))
      expect(described_class.billboard_append_bb_param(html, "50")).to eq(
        "<style>.billyb { color: red }</style>\n<div class=\"billyb\">This is a raw div " \
        "<a href=\"https://example.com?bb=50\">hello</a>\n</div>",
      )
    end

    it "matches Nokogiri::HTML serialization across 1,000 randomized nested block structures" do
      rng = Random.new(20_261_125)
      tags = %w[div p section article header footer h2 blockquote ul ol dl dd dt li aside nav figure form
                center address menu fieldset legend span b i a em small strong]
      leaves = ['<a href="https://example.com?x=1">L</a>', "<b>b</b>", "<span>s</span>",
                '<img src="/i.png" alt="a">', "<br>", "<hr>", "text", " ", "\n", "<em>e</em>"]
      build = lambda do |depth|
        Array.new(rng.rand(0..4)) do
          if depth < 3 && rng.rand < 0.5
            tag = tags[rng.rand(tags.size)]
            "<#{tag}>#{build.call(depth + 1)}</#{tag}>"
          else
            leaves[rng.rand(leaves.size)]
          end
        end.join
      end
      top_level = %w[div p section h2 ul ol blockquote form center style hr]

      1_000.times do |i|
        html = Array.new(rng.rand(1..3)) do
          tag = top_level[rng.rand(top_level.size)]
          case tag
          when "style" then "<style>.a { color: red }</style>"
          when "hr" then "<hr>"
          else "<#{tag}>#{build.call(1)}</#{tag}>"
          end
        end.join(["", "\n", " "][rng.rand(3)])
        bb_id = (i + 1).to_s

        actual = described_class.billboard_append_bb_param(html, bb_id)
        next if actual.nil?

        expect(actual).to eq(legacy_with_bb_param(html, bb_id)), "iteration #{i}: #{html.inspect}"
      end
    end
  end

  describe ".billboard_extract_internal_article_paths" do
    def legacy_extract_path(href, internal_hosts)
      return if href.nil? || href.strip.empty? || !href.start_with?("http", "/")

      uri = URI.parse(href)
      host = uri.host&.downcase&.delete_prefix("www.")
      return unless host.nil? || internal_hosts.include?(host)

      path = uri.path
      path.chomp("/").downcase if path && !path.strip.empty? && path != "/"
    rescue URI::InvalidURIError
      nil
    end

    def legacy_extract_internal_article_paths(html, internal_hosts)
      return [] if html.strip.empty?

      doc = Nokogiri::HTML("<html><body>#{html}</body></html>")
      doc.css("a").filter_map { |link| legacy_extract_path(link["href"], internal_hosts) }.uniq
    end

    it "defers to nil on entity-encoded, invalid percent-escape, ambiguous comment, or invalid URI hrefs" do
      expect(
        described_class.billboard_extract_internal_article_paths('<a href="/a&#47;b">x</a>', ["dev.to"]),
      ).to be_nil
      expect(
        described_class.billboard_extract_internal_article_paths('<a href="https://dev.to/bad path">x</a>', ["dev.to"]),
      ).to be_nil
      expect(
        described_class.billboard_extract_internal_article_paths('<a href="/ben/offer%">x</a>', ["dev.to"]),
      ).to be_nil
      expect(
        described_class.billboard_extract_internal_article_paths(
          '<!-- note --!><a href="/ben/my-post">Post</a><!-- tail -->', ["dev.to"]
        ),
      ).to be_nil
      expect(
        described_class.billboard_extract_internal_article_paths(
          '<a href="/ben/one">1</a><a_widget href="/ben/other">2</a_widget>', ["dev.to"]
        ),
      ).to be_nil
    end

    it "matches Nokogiri::HTML + URI across 1,000 randomized billboard HTML snippets" do
      rng = Random.new(424_242)
      internal_hosts = ["dev.to", "sub.dev.to", "customdomain.com"]
      hrefs = [
        "/ben/my-post",
        "/Ben/My-Post/",
        "https://dev.to/alice/post-1?utm=1#top",
        "https://dev.to/alice/post-1?utm_source=bb&amp;utm_medium=sidebar#top",
        "https://www.dev.to/alice/Post-1/",
        "https://sub.dev.to/org/article-2",
        "http://customdomain.com:8080/team/hello-world/",
        "//www.dev.to/proto/relative",
        "https://external.example.com/other/post",
        "/",
        "mailto:hi@example.com",
        "#fragment",
      ]

      1_000.times do |i|
        anchors = Array.new(rng.rand(0..5)) { %(<a href="#{hrefs[rng.rand(hrefs.size)]}">Link</a>) }
        html = "<div><p>Promo #{i}</p>#{anchors.join(' ')}</div>"

        actual = described_class.billboard_extract_internal_article_paths(html, internal_hosts)
        expected = legacy_extract_internal_article_paths(html, internal_hosts)

        expect(actual).to eq(expected), "iteration #{i}: #{html.inspect}"
      end
    end
  end

  describe ".normalize_overly_nested_lists" do
    def legacy_normalize_overly_nested_lists(content)
      current_fence_marker = nil

      content.each_line.map do |line|
        if current_fence_marker
          fence_char = current_fence_marker[0]
          min_len = current_fence_marker.length
          current_fence_marker = nil if line.match?(/^\s*#{Regexp.escape(fence_char)}{#{min_len},}\s*$/)
          next line
        end

        opening_marker = line[/^\s*((`{3,}|~{3,}))/i, 1]
        if opening_marker
          current_fence_marker = opening_marker
          next line
        end

        line.gsub(/^([ \t]+)([-*+]|\d+\.)[ \t]+(.*)$/) do
          indent = Regexp.last_match(1)
          marker = Regexp.last_match(2)
          text   = Regexp.last_match(3)

          normalized_indent = indent.include?("\t") ? indent[0, 4] : indent[0, 16]
          "#{normalized_indent}#{marker} #{text}"
        end
      end.join
    end

    it "handles empty strings, CRLF, fenced blocks, and defers non-UTF-8 encodings" do
      expect(described_class.normalize_overly_nested_lists("")).to eq("")
      expect(described_class.normalize_overly_nested_lists("  - ok\n")).to eq("  - ok\n")
      expect(described_class.normalize_overly_nested_lists("#{' ' * 20}- deep\r\n")).to eq("#{' ' * 16}- deep\r\n")
      expect(described_class.normalize_overly_nested_lists("\t\t\t\t\t1.  tab\n")).to eq("\t\t\t\t1. tab\n")
      expect(described_class.normalize_overly_nested_lists("plain".encode("US-ASCII"))).to be_nil
    end

    it "matches legacy_normalize_overly_nested_lists across 1,000 randomized documents" do
      rng = Random.new(424_242)
      indents = ["", "  ", "    ", " " * 16, " " * 20, " " * 24, "\t", "\t\t\t\t\t", " \t\t  \t"]
      markers = ["-", "*", "+", "1.", "42.", "notalist"]
      seps = [" ", "   ", "\t", " \t "]
      texts = ["item", "deep [link](https://dev.to)", "日本語 🚀", ""]
      newlines = ["\n", "\r\n"]

      1_000.times do |i|
        lines = Array.new(rng.rand(1..12)) do
          case rng.rand(10)
          when 0
            "```ruby#{newlines[rng.rand(2)]}"
          when 1
            "```#{newlines[rng.rand(2)]}"
          when 2
            "~~~~#{newlines[rng.rand(2)]}"
          else
            "#{indents[rng.rand(indents.size)]}#{markers[rng.rand(markers.size)]}" \
            "#{seps[rng.rand(seps.size)]}#{texts[rng.rand(texts.size)]}#{newlines[rng.rand(2)]}"
          end
        end
        doc = lines.join
        doc = doc.chomp if rng.rand(3).zero?

        actual = described_class.normalize_overly_nested_lists(doc)
        expected = legacy_normalize_overly_nested_lists(doc)
        expect(actual).to eq(expected), "iteration #{i}: #{doc.inspect}"
      end
    end
  end

  describe ".redcarpet_slugify_header and .redcarpet_render_header" do
    def legacy_slugify_header(title)
      stripped = described_class.full_sanitize(title)
      downcased = stripped.downcase
      without_emoji = described_class.strip_rgi_emoji(downcased) || downcased
      without_emoji.strip.gsub(/[[:punct:]]/u, "").gsub(/\s+/, "-")
    end

    def legacy_render_header(title, header_number)
      anchor_link = legacy_slugify_header(title)
      <<~HEREDOC
        <h#{header_number}>
          <a name="#{anchor_link}" href="##{anchor_link}" class="anchor">
          </a>
          #{title}
        </h#{header_number}>
      HEREDOC
    end

    it "defers non-ASCII non-emoji headings and non-UTF-8 strings to nil" do
      expect(described_class.redcarpet_slugify_header("日本語見出し")).to be_nil
      expect(described_class.redcarpet_render_header("Café Résumé", 2)).to be_nil
      expect(described_class.redcarpet_slugify_header("Hello".encode("US-ASCII"))).to be_nil
    end

    it "matches legacy_slugify_header and legacy_render_header across 1,000 randomized headings" do
      rng = Random.new(424_242)
      tokens = [
        "Hello", "World", "Ruby", "3.3", "🚀", "🔥", "<em>v2.0</em>", "<code>foo_bar</code>",
        "!", "?", "---", ":", "/", "  ", "\t", "a-b", "(test)", "100%", "C++"
      ]

      1_000.times do |i|
        title = Array.new(rng.rand(1..6)) { tokens[rng.rand(tokens.size)] }.join(" ")
        level = rng.rand(1..6)

        expect(described_class.redcarpet_slugify_header(title))
          .to eq(legacy_slugify_header(title)), "slugify iteration #{i}: #{title.inspect}"
        expect(described_class.redcarpet_render_header(title, level))
          .to eq(legacy_render_header(title, level)), "render_header iteration #{i}: #{title.inspect}"
      end
    end
  end

  describe ".redcarpet_extract_img_attrs" do
    it "defers malformed tags, entities, and preceding tags to nil" do
      expect(described_class.redcarpet_extract_img_attrs("<img src='https://example.com/a.png")).to be_nil
      expect(
        described_class.redcarpet_extract_img_attrs('<img src="https://example.com/a.png" alt="a &amp; b"/>'),
      ).to be_nil
      expect(
        described_class.redcarpet_extract_img_attrs('<span><img src="https://example.com/a.png"/></span>'),
      ).to be_nil
      expect(described_class.redcarpet_extract_img_attrs("<img src=https://example.com/a.png>")).to be_nil
    end

    it "matches Nokogiri::HTML(content).at_css('img') across 1,000 randomized <img> tags" do
      require "nokogiri"
      rng = Random.new(424_242)
      urls = ["https://example.com/a.png", "/local/pic.jpg", "https://cdn.dev.to/img/123.webp", ""]
      alts = [nil, "", "alt text", "hello world", "日本語 🚀"]
      titles = [nil, "", "my title", "badge 1"]
      quotes = ['"', "'"]

      1_000.times do |i|
        q1 = quotes[rng.rand(2)]
        q2 = quotes[rng.rand(2)]
        q3 = quotes[rng.rand(2)]
        parts = []
        parts << "src=#{q1}#{urls[rng.rand(urls.size)]}#{q1}" if rng.rand(10) != 0
        alt = alts[rng.rand(alts.size)]
        parts << "alt=#{q2}#{alt}#{q2}" unless alt.nil?
        title = titles[rng.rand(titles.size)]
        parts << "title=#{q3}#{title}#{q3}" unless title.nil?
        parts.shuffle!(random: rng)
        closing = rng.rand(2).zero? ? "/>" : " >"
        html = "<img #{parts.join(' ')}#{closing}"

        doc = Nokogiri::HTML(html)
        img = doc.at_css("img")
        expected = [img["src"], img["alt"] || nil, img["title"] || nil]
        actual = described_class.redcarpet_extract_img_attrs(html)
        expect(actual).to eq(expected), "iteration #{i}: #{html.inspect}"
      end
    end
  end

  describe ".redcarpet_render_image and .redcarpet_render_link" do
    def legacy_allowed_uri?(uri, allow_data: false)
      return true if uri.nil?

      str = uri.to_s
      prev = nil
      while str != prev
        prev = str
        str = CGI.unescape_html(str)
      end
      unescaped = str.strip
      return false if !allow_data && unescaped.gsub(/[\x00-\x20]+/, "").match?(/\Adata:/i)

      Loofah::HTML5::Scrub.allowed_uri?(unescaped)
    end

    def legacy_escape_uri(uri)
      uri.to_s.gsub('"', "&quot;").gsub("<", "&lt;").gsub(">", "&gt;")
    end

    def legacy_escape_attr(val)
      ERB::Util.html_escape(CGI.unescapeHTML(val.to_s))
    end

    def legacy_render_image(link, resolved_url, title, alt_text)
      return "" unless legacy_allowed_uri?(link, allow_data: true)

      safe_url = legacy_escape_uri(resolved_url)
      title_attr = title ? %( title="#{legacy_escape_attr(title)}") : ""
      alt_attr = alt_text ? %( alt="#{legacy_escape_attr(alt_text)}") : ""
      %(<img src="#{safe_url}"#{title_attr}#{alt_attr}/>)
    end

    def legacy_render_link(link, content, link_attrs_html, app_protocol, app_domain, raw_href: false)
      if raw_href
        return %(<a>#{content}</a>) unless legacy_allowed_uri?(link)

        return %(<a href="#{legacy_escape_uri(link)}">#{content}</a>)
      end

      return :nested_link if %r{<a\s.+/a>}.match?(content)
      return %(<a>#{content}</a>) unless legacy_allowed_uri?(link)

      safe_link = legacy_escape_uri(link)
      if (%r{\Ahttps?://\S+}.match? link) || link.nil?
        %(<a href="#{safe_link}"#{link_attrs_html}>#{content}</a>)
      elsif /\A\w+:/.match?(link)
        %(<a href="#{safe_link}"#{link_attrs_html}>#{content}</a>)
      elsif /\.{1}/.match? link
        %(<a href="//#{safe_link}"#{link_attrs_html}>#{content}</a>)
      elsif link.start_with?("#")
        %(<a href="#{safe_link}"#{link_attrs_html}>#{content}</a>)
      else
        %(<a href="#{app_protocol}#{app_domain}#{safe_link}"#{link_attrs_html}>#{content}</a>)
      end
    end

    it "defers entity-encoded schemes, data: images, and & in alt/title to nil" do
      expect(described_class.redcarpet_render_link("javascript&#58;alert(1)", "x", "", "https://", "dev.to")).to be_nil
      expect(
        described_class.redcarpet_render_image("data:image/png;base64,abc", "data:image/png;base64,abc", nil, nil),
      ).to be_nil
      expect(
        described_class.redcarpet_render_image(
          "https://example.com/a.png", "https://example.com/a.png", "a &amp; b", nil
        ),
      ).to be_nil
      expect(described_class.redcarpet_render_link("irc://irc.example.com", "chat", "", "https://", "dev.to")).to be_nil
    end

    it "matches legacy_render_image and legacy_render_link across 1,000 randomized inputs" do
      require "cgi"
      require "erb"
      require "loofah"

      rng = Random.new(424_242)
      links = [
        nil,
        "",
        "https://github.com/forem/forem?a=1&b=2",
        "http://example.com/path\"<tag>",
        "github.com",
        "/t/career",
        "/docs/v1.2",
        "#chapter-1",
        "#v1.2",
        "mailto:test@example.com",
        "tel:+1234567890",
        "ftp://files.example.com",
        "javascript:alert(1)",
        "JAVASCRIPT:alert(1)",
        "vbscript:msgbox(1)",
        "data:text/html,<script>alert(1)</script>",
        "a/b:c",
      ]
      contents = [
        nil,
        "",
        "click here",
        "<strong>bold</strong>",
        "<a href=\"/x\">nested</a>",
        "<a é='x'>nested</a>",
        "<a é/a>",
        "<a /a>",
        "<a\nhref=\"/x\">multiline</a>",
        "日本語 🚀",
      ]
      attrs_list = ["", ' rel="nofollow"', ' target="_blank" rel="noopener"']
      titles = [nil, "", "simple title", 'quote " and <tag>']
      alts = [nil, "", "alt text", "x'y <z>"]

      1_000.times do |i|
        link = links[rng.rand(links.size)]
        content = contents[rng.rand(contents.size)]
        attrs_html = attrs_list[rng.rand(attrs_list.size)]
        raw_href = rng.rand(4).zero?

        actual_link = described_class.redcarpet_render_link(
          link, content, attrs_html, "https://", "dev.to", raw_href: raw_href
        )
        expected_link = legacy_render_link(
          link, content, attrs_html, "https://", "dev.to", raw_href: raw_href
        )
        expect(actual_link).to eq(expected_link),
                               "link iter #{i}: link=#{link.inspect} content=#{content.inspect} raw=#{raw_href}"

        next if link&.downcase&.start_with?("data:")

        resolved = link&.start_with?("http://", "https://") && rng.rand(2).zero? ? "https://cdn.dev.to/x.png" : link
        title = titles[rng.rand(titles.size)]
        alt = alts[rng.rand(alts.size)]
        actual_img = described_class.redcarpet_render_image(link, resolved, title, alt)
        expected_img = legacy_render_image(link, resolved, title, alt)
        expect(actual_img).to eq(expected_img), "image iteration #{i}: link=#{link.inspect}"
      end
    end
  end

  describe ".format_iso_date" do
    it "matches Time#strftime('%F') across edge dates and timezone offsets" do
      [
        [0, 0],
        [0, -18_000],
        [-1, 0],
        [1_583_019_000, 0],
        [1_583_019_000, 7_200],
        [951_782_400, 0], # 2000-02-29
        [1_700_000_000, 19_800], # UTC+05:30
        [1_700_000_000, -28_800], # UTC-08:00
      ].each do |secs, offset|
        expected = Time.at(secs, in: offset).strftime("%F")
        expect(described_class.format_iso_date(secs, offset)).to eq(expected)
      end
    end

    it "returns nil for out-of-domain years and non-integer inputs" do
      expect(described_class.format_iso_date(253_402_300_800, 0)).to be_nil
      expect(described_class.format_iso_date(-62_167_219_201, 0)).to be_nil
      expect(described_class.format_iso_date("123", 0)).to be_nil
      expect(described_class.format_iso_date(0, "0")).to be_nil
    end

    it "matches Time#strftime('%F') across 1,000 randomized timestamps and offsets" do
      rng = Random.new(424_242)
      offsets = [-43_200, -28_800, -18_000, -14_400, 0, 3_600, 7_200, 19_800, 32_400, 50_400]

      1_000.times do |i|
        secs = rng.rand(-2_208_988_800..4_102_444_800) # 1900..2100
        offset = offsets[rng.rand(offsets.size)]
        expected = Time.at(secs, in: offset).strftime("%F")
        actual = described_class.format_iso_date(secs, offset)
        expect(actual).to eq(expected), "iter #{i}: secs=#{secs} offset=#{offset}"
      end
    end
  end

  describe ".serialize_sitemap_index_xml" do
    let(:legacy_sitemap_index_xml) do
      lambda do |base_url, articles_count, page_limit, include_users_and_tags|
        base = Addressable::URI.parse(base_url)
        out = +"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" \
               "<sitemapindex xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n"
        if articles_count > page_limit
          (0..(articles_count / page_limit)).each do |n|
            loc = ERB::Util.html_escape(base.join("sitemap-posts-#{n}.xml").normalize.to_s)
            out << "      <sitemap>\n          <loc>#{loc}</loc>\n      </sitemap>\n"
          end
        else
          loc = ERB::Util.html_escape(base.join("sitemap-posts.xml").normalize.to_s)
          out << "      <sitemap>\n        <loc>#{loc}</loc>\n    </sitemap>\n"
        end
        if include_users_and_tags
          users_loc = ERB::Util.html_escape(base.join("sitemap-users.xml").normalize.to_s)
          tags_loc = ERB::Util.html_escape(base.join("sitemap-tags.xml").normalize.to_s)
          out << "  <sitemap>\n      <loc>#{users_loc}</loc>\n  </sitemap>\n"
          out << "  <sitemap>\n      <loc>#{tags_loc}</loc>\n  </sitemap>\n"
        end
        out << "</sitemapindex>\n"
        out
      end
    end

    it "returns nil for out-of-domain inputs" do
      expect(described_class.serialize_sitemap_index_xml("https://dev.to", -1, 750)).to be_nil
      expect(described_class.serialize_sitemap_index_xml("https://dev.to", 10, 0)).to be_nil
      expect(described_class.serialize_sitemap_index_xml("ftp://dev.to", 10, 750)).to be_nil
      expect(described_class.serialize_sitemap_index_xml("https://dev.to/sub/", 10, 750)).to be_nil
      expect(described_class.serialize_sitemap_index_xml("https://dev.to?x=1", 10, 750)).to be_nil
      expect(described_class.serialize_sitemap_index_xml(nil, 10, 750)).to be_nil
    end

    it "matches app/views/sitemaps/index.xml.erb across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      base_urls = [
        "https://dev.to",
        "http://localhost:3000",
        "https://blog.mlh.com",
        "https://DEV.TO:443",
      ]

      1_000.times do |i|
        base_url = base_urls[rng.rand(base_urls.size)]
        page_limit = [1, 5, 25, 750][rng.rand(4)]
        articles_count = rng.rand(0..(page_limit * 5))
        include_users_and_tags = rng.rand(2).zero?

        actual = described_class.serialize_sitemap_index_xml(
          base_url, articles_count, page_limit, include_users_and_tags: include_users_and_tags
        )
        expected = legacy_sitemap_index_xml.call(
          base_url, articles_count, page_limit, include_users_and_tags
        )
        expect(actual).to eq(expected),
                          "iter #{i}: base=#{base_url} count=#{articles_count} limit=#{page_limit}"
      end
    end
  end

  describe ".serialize_sitemap_urlset_xml" do
    let(:legacy_sitemap_urlset_xml) do
      lambda do |base_url, rows, path_prefix:|
        base = Addressable::URI.parse(base_url)
        out = +"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" \
               "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n"
        rows.each do |raw_path, timestamp|
          loc = ERB::Util.html_escape(base.join("#{path_prefix}#{raw_path}").normalize.to_s)
          lastmod = ERB::Util.html_escape(timestamp.strftime("%F"))
          out << "    <url>\n        <loc>#{loc}</loc>\n        <lastmod>#{lastmod}</lastmod>\n    </url>\n"
        end
        out << "</urlset>\n"
        out
      end
    end

    it "returns nil for out-of-domain rows so SitemapsController falls back to ERB" do
      now = Time.utc(2024, 6, 15, 12, 0, 0)
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", [["café", now]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", [["/a/../b", now]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to/sub/", [["ben", now]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", [["/a", nil]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", [["/a", Date.new(2024, 6, 15)]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", [[nil, now]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", [["/a"]])).to be_nil
      expect(described_class.serialize_sitemap_urlset_xml("https://dev.to", nil)).to be_nil
    end

    it "matches app/views/sitemaps/{posts,users,tags}.xml.erb across 1,000 randomized batches" do
      rng = Random.new(424_242)
      base_urls = ["https://dev.to", "http://blog.mlh.com", "http://localhost:3000"]
      prefixes = ["", "/", "/t/"]
      paths = [
        "/ben/hello-world-123",
        "/alice/rust-and-ruby-42",
        "my-custom-slug",
        "ruby",
        "c_sharp",
        "user_42",
        "/org/post?a=1&b=2",
        "/org/it's-a-test",
      ]
      offsets = [-28_800, -18_000, 0, 7_200, 19_800]

      1_000.times do |i|
        base_url = base_urls[rng.rand(base_urls.size)]
        path_prefix = prefixes[rng.rand(prefixes.size)]
        rows = Array.new(rng.rand(0..8)) do
          p = paths[rng.rand(paths.size)]
          t = Time.at(rng.rand(1_262_304_000..1_893_456_000), in: offsets[rng.rand(offsets.size)])
          [p, t]
        end

        actual = described_class.serialize_sitemap_urlset_xml(base_url, rows, path_prefix: path_prefix)
        if rows.any? { |raw_path, _| described_class.join_url(base_url, "#{path_prefix}#{raw_path}").nil? }
          expect(actual).to be_nil,
                            "iter #{i}: expected nil deferral for out-of-domain URL"
        else
          expected = legacy_sitemap_urlset_xml.call(base_url, rows, path_prefix: path_prefix)
          expect(actual).to eq(expected),
                            "iter #{i}: base=#{base_url} prefix=#{path_prefix.inspect} rows=#{rows.size}"
        end
      end
    end
  end

  describe "analytics activity aggregation and streaming JSON kernels" do
    let(:reaction_categories) { %w[like readinglist unicorn exploding_head raised_hands fire] }

    let(:legacy_aggregate_totals) do
      lambda do |activities, start_iso, end_iso|
        in_range = lambda do |iso|
          return true unless start_iso && end_iso

          iso >= start_iso && iso <= end_iso
        end

        pv_total = 0
        sum_read = 0
        logged_count = 0
        activities.each do |a|
          a[:daily_page_views].each do |iso, raw|
            next unless in_range.call(iso)

            pv_total += raw["total"].to_i
            sum_read += raw["sum_read_seconds"].to_i
            logged_count += raw["logged_in_count"].to_i
          end
        end
        avg = logged_count.positive? ? (sum_read.to_f / logged_count).round : 0

        rx = { "total" => 0, "like" => 0, "readinglist" => 0, "unicorn" => 0,
               "exploding_head" => 0, "raised_hands" => 0, "fire" => 0 }
        reactors = Set.new
        activities.each do |a|
          a[:daily_reactions].each do |iso, raw|
            next unless in_range.call(iso)

            reaction_categories.each { |c| rx[c] += raw[c].to_i }
            rx["total"] += raw["total"].to_i
            Array(raw["reactor_ids"]).each { |uid| reactors << uid }
          end
        end

        cm_total = 0
        activities.each do |a|
          a[:daily_comments].each do |iso, n|
            next unless in_range.call(iso)

            cm_total += n.to_i
          end
        end

        [
          cm_total,
          rx["total"], rx["like"], rx["readinglist"], rx["unicorn"],
          rx["exploding_head"], rx["raised_hands"], rx["fire"], reactors.size,
          pv_total, avg, pv_total * avg
        ]
      end
    end

    let(:legacy_aggregate_referrers) do
      lambda do |activities, start_iso, end_iso, top|
        counts = Hash.new(0)
        activities.each do |a|
          a[:daily_referrers].each do |iso, day_hash|
            next if start_iso && end_iso && !(iso >= start_iso && iso <= end_iso)

            day_hash.each { |domain, n| counts[domain] += n.to_i }
          end
        end
        counts.each_with_index
          .sort_by { |(_, n), idx| [-n, idx] }
          .first(top)
          .map { |(d, n), _| [d, n] }
      end
    end

    let(:legacy_grouped_by_day) do
      lambda do |activities, follows_by_iso, start_iso, end_iso, weekly_bucketing, weekly_start_iso, cutoff_iso|
        pv_raw = Hash.new { |h, k| h[k] = { "total" => 0, "sum_read_seconds" => 0, "logged_in_count" => 0 } }
        rx_raw = Hash.new do |h, k|
          h[k] = { "total" => 0, "like" => 0, "readinglist" => 0, "unicorn" => 0,
                   "exploding_head" => 0, "raised_hands" => 0, "fire" => 0, "reactor_ids" => [] }
        end
        cm_raw = Hash.new(0)

        activities.each do |a|
          a[:daily_page_views].each do |iso, raw|
            next unless iso >= start_iso && iso <= end_iso

            pv_raw[iso]["total"] += raw["total"].to_i
            pv_raw[iso]["sum_read_seconds"] += raw["sum_read_seconds"].to_i
            pv_raw[iso]["logged_in_count"] += raw["logged_in_count"].to_i
          end
          a[:daily_reactions].each do |iso, raw|
            next unless iso >= start_iso && iso <= end_iso

            reaction_categories.each { |c| rx_raw[iso][c] += raw[c].to_i }
            rx_raw[iso]["total"] += raw["total"].to_i
            rx_raw[iso]["reactor_ids"].concat(Array(raw["reactor_ids"]))
          end
          a[:daily_comments].each do |iso, n|
            next unless iso >= start_iso && iso <= end_iso

            cm_raw[iso] += n.to_i
          end
        end

        start_d = Date.iso8601(start_iso)
        end_d = Date.iso8601(end_iso)
        bucket_dates = []
        if weekly_bucketing
          cutoff_d = Date.iso8601(cutoff_iso)
          week = Date.iso8601(weekly_start_iso)
          while week < cutoff_d
            bucket_dates << week
            week += 7
          end
          daily_start = [cutoff_d, start_d].max
          bucket_dates.concat((daily_start..end_d).to_a)
        else
          bucket_dates.concat((start_d..end_d).to_a)
        end

        stats = {}
        bucket_dates.each do |date|
          iso = date.iso8601
          keys = if weekly_bucketing && date < Date.iso8601(cutoff_iso)
                   w_start = [date, start_d].max
                   w_end = [date + 6, Date.iso8601(cutoff_iso) - 1, end_d].min
                   (w_start..w_end).map(&:iso8601)
                 else
                   [iso]
                 end

          cm_sum = keys.sum { |d| cm_raw[d].to_i }
          rx_base = { total: 0, like: 0, readinglist: 0, unicorn: 0,
                      exploding_head: 0, raised_hands: 0, fire: 0, unique_reactors: 0 }
          rset = Set.new
          keys.each do |d|
            sub = rx_raw[d]
            next if sub.empty?

            rx_base[:total] += sub["total"].to_i
            reaction_categories.each { |c| rx_base[c.to_sym] += sub[c].to_i }
            sub["reactor_ids"].each { |uid| rset << uid }
          end
          rx_base[:unique_reactors] = rset.size

          pv_t = 0
          pv_s = 0
          pv_l = 0
          keys.each do |d|
            sub = pv_raw[d]
            next if sub.empty?

            pv_t += sub["total"].to_i
            pv_s += sub["sum_read_seconds"].to_i
            pv_l += sub["logged_in_count"].to_i
          end
          pv_avg = pv_l.positive? ? (pv_s.to_f / pv_l).round : 0

          stats[iso] = {
            comments: { total: cm_sum },
            follows: { total: follows_by_iso[iso] || 0 },
            reactions: rx_base,
            page_views: { total: pv_t, average_read_time_in_seconds: pv_avg,
                          total_read_time_in_seconds: pv_t * pv_avg }
          }
        end
        stats
      end
    end

    it "returns nil for out-of-domain JSON types and invalid arguments so callers fall back cleanly",
       :aggregate_failures do
      expect(described_class.analytics_aggregate_totals(['{"2024-01-01":{"total":1.5}}'], [], [])).to be_nil
      expect(described_class.analytics_aggregate_totals([], ['{"2024-01-01":{"reactor_ids":["x"]}}'], [])).to be_nil
      expect(described_class.analytics_aggregate_totals([], ['{"2024-01-01":{"reactor_ids":42}}'], [])).to be_nil
      expect(described_class.analytics_aggregate_totals(["not json"], [], [])).to be_nil
      expect(described_class.analytics_aggregate_totals(nil, [], [])).to be_nil

      expect(described_class.analytics_aggregate_referrers(['{"2024-01-01":{"a.com":1}}'], top: -1)).to be_nil
      expect(described_class.analytics_aggregate_referrers(["{bad"], top: 5)).to be_nil

      expect(described_class.analytics_aggregate_grouped_by_day(
               [], [], [], {}, start_iso: "bad", end_iso: "2024-01-02"
             )).to be_nil
      expect(described_class.analytics_grouped_by_day_json(
               [], [], [], {}, start_iso: "2024-01-01", end_iso: "2024-01-02",
                               weekly_bucketing: true, weekly_start_iso: "2024-01-05", cutoff_iso: "2024-01-02"
             )).to be_nil
      expect(described_class.analytics_dashboard_json(
               [[], [], []], follows_by_iso: {}, follows_total: 0,
                             window: ["2024-01-01", "2024-01-01", false, nil, nil],
                             top_contributors_json: "[]", follower_engagement_json: "{}",
                             start_date_floor_iso: "2024-01-01"
             )).to be_nil
      expect(described_class.analytics_dashboard_json(
               [[], [], [], []], follows_by_iso: {}, follows_total: 0,
                                 window: ["2024-01-01", "2024-01-01", false, nil, nil],
                                 top_contributors_json: "", follower_engagement_json: "{}",
                                 start_date_floor_iso: "2024-01-01"
             )).to be_nil
      # i64::MAX / 1 rounds in f64 to 2^63 (Bignum in Ruby) -> defer cleanly instead of saturating.
      expect(described_class.analytics_aggregate_totals(
               ['{"2024-01-01":{"total":1,"sum_read_seconds":9223372036854775807,"logged_in_count":1}}'],
               [], []
             )).to be_nil
      # Postgres jsonb::text whitespace formatting (spaces after `:` and `,`).
      expect(described_class.analytics_aggregate_totals(
               ['{"2024-01-01": {"total": 4, "sum_read_seconds": 60, "logged_in_count": 2}}'],
               ['{"2024-01-01": {"total": 2, "like": 2, "reactor_ids": [1, 2]}}'],
               ['{"2024-01-01": 3}'],
             )).to eq([3, 2, 2, 0, 0, 0, 0, 0, 2, 4, 30, 120])
    end

    it "matches the legacy Ruby analytics aggregation and JSON encoding across 1,000 randomized payloads" do
      rng = Random.new(424_242)
      domains_pool = [
        "google.com", "dev.to", "github.com", "t.co", "reddit.com", "news.ycombinator.com",
        "sub.example.org", "a<b&c>.test", "quote\"slash\\domain.io", "café.dev", "日本語.jp"
      ]

      1_000.times do |i|
        weekly = rng.rand(3).zero?
        if weekly
          start_d = Date.new(2019, 1, 1) + rng.rand(0..200)
          span = rng.rand(181..400)
          end_d = start_d + span
          cutoff_d = end_d - 180
          weekly_start_d = start_d - ((start_d.wday + 6) % 7) # Monday
          weekly_start_iso = weekly_start_d.iso8601
          cutoff_iso = cutoff_d.iso8601
        else
          start_d = Date.new(2020, 1, 1) + rng.rand(0..365)
          end_d = start_d + rng.rand(0..30)
          weekly_start_iso = nil
          cutoff_iso = nil
        end
        start_iso = start_d.iso8601
        end_iso = end_d.iso8601

        num_articles = rng.rand(0..5)
        activities = Array.new(num_articles) do
          pv = {}
          rx = {}
          cm = {}
          rf = {}

          rng.rand(0..8).times do
            day = (start_d - 10 + rng.rand(0..((end_d - start_d).to_i + 20))).iso8601
            if rng.rand(2).zero?
              pv[day] = {
                "total" => rng.rand(0..500),
                "sum_read_seconds" => rng.rand(0..10_000),
                "logged_in_count" => rng.rand(0..50)
              }
            end
            if rng.rand(2).zero?
              counts = {
                "like" => rng.rand(0..10),
                "readinglist" => rng.rand(0..5),
                "unicorn" => rng.rand(0..5),
                "exploding_head" => rng.rand(0..3),
                "raised_hands" => rng.rand(0..3),
                "fire" => rng.rand(0..3)
              }
              counts["total"] = counts.values.sum
              counts["reactor_ids"] = Array.new(rng.rand(0..8)) { rng.rand(1..20) }
              rx[day] = counts
            end
            cm[day] = rng.rand(0..20) if rng.rand(2).zero?
            next unless rng.rand(2).zero?

            day_refs = {}
            rng.rand(1..4).times do
              day_refs[domains_pool[rng.rand(domains_pool.size)]] = rng.rand(1..100)
            end
            rf[day] = day_refs
          end

          { daily_page_views: pv, daily_reactions: rx, daily_comments: cm, daily_referrers: rf }
        end

        pv_jsons = activities.map { |a| JSON.generate(a[:daily_page_views]) }
        rx_jsons = activities.map { |a| JSON.generate(a[:daily_reactions]) }
        cm_jsons = activities.map { |a| JSON.generate(a[:daily_comments]) }
        ref_jsons = activities.map { |a| JSON.generate(a[:daily_referrers]) }

        follows_by_iso = {}
        rng.rand(0..4).times do
          key = (start_d + rng.rand(0..[(end_d - start_d).to_i, 0].max)).iso8601
          follows_by_iso[key] = rng.rand(0..15)
        end
        follows_by_iso[weekly_start_iso] = rng.rand(1..10) if weekly_start_iso
        follows_total = rng.rand(0..100)

        # 1. Totals (both ranged and all-time)
        range_start = rng.rand(2).zero? ? start_iso : nil
        range_end = range_start ? end_iso : nil
        actual_totals = described_class.analytics_aggregate_totals(
          pv_jsons, rx_jsons, cm_jsons, start_iso: range_start, end_iso: range_end
        )
        expected_totals = legacy_aggregate_totals.call(activities, range_start, range_end)
        expect(actual_totals).to eq(expected_totals), "iter #{i}: totals mismatch"

        # 2. Referrers
        top_n = rng.rand(0..10)
        actual_refs = described_class.analytics_aggregate_referrers(
          ref_jsons, start_iso: range_start, end_iso: range_end, top: top_n
        )
        expected_refs = legacy_aggregate_referrers.call(activities, range_start, range_end, top_n)
        expect(actual_refs).to eq(expected_refs), "iter #{i}: referrers mismatch"

        # 3. Grouped by day (Ruby Hash + streaming JSON)
        actual_grouped = described_class.analytics_aggregate_grouped_by_day(
          pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
          start_iso: start_iso, end_iso: end_iso,
          weekly_bucketing: weekly, weekly_start_iso: weekly_start_iso, cutoff_iso: cutoff_iso
        )
        expected_grouped = legacy_grouped_by_day.call(
          activities, follows_by_iso, start_iso, end_iso, weekly, weekly_start_iso, cutoff_iso
        )
        expect(actual_grouped).to eq(expected_grouped), "iter #{i}: grouped_by_day mismatch"

        actual_grouped_json = described_class.analytics_grouped_by_day_json(
          pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
          start_iso: start_iso, end_iso: end_iso,
          weekly_bucketing: weekly, weekly_start_iso: weekly_start_iso, cutoff_iso: cutoff_iso
        )
        expect(actual_grouped_json).not_to be_nil, "iter #{i}: grouped_by_day_json returned nil"
        expect(actual_grouped_json).to eq(expected_grouped.to_json),
                                       "iter #{i}: grouped_by_day_json mismatch"

        # 4. Fused Tier 2 dashboard JSON
        all_totals_arr = legacy_aggregate_totals.call(activities, nil, nil)
        expected_all_totals = {
          comments: { total: all_totals_arr[0] },
          follows: { total: follows_total },
          reactions: {
            total: all_totals_arr[1], like: all_totals_arr[2], readinglist: all_totals_arr[3],
            unicorn: all_totals_arr[4], exploding_head: all_totals_arr[5],
            raised_hands: all_totals_arr[6], fire: all_totals_arr[7], unique_reactors: all_totals_arr[8]
          },
          page_views: {
            total: all_totals_arr[9], average_read_time_in_seconds: all_totals_arr[10],
            total_read_time_in_seconds: all_totals_arr[11]
          }
        }
        expected_dash_refs = {
          domains: legacy_aggregate_referrers.call(activities, start_iso, end_iso, 20)
            .map { |d, c| { domain: d, count: c } }
        }
        expected_dashboard = {
          historical: expected_grouped,
          totals: expected_all_totals,
          referrers: expected_dash_refs,
          top_contributors: [],
          follower_engagement: { total_followers: follows_total, engaged_followers: 0, ratio: 0.0 },
          start_date_floor: start_iso
        }
        actual_dash_json = described_class.analytics_dashboard_json(
          [pv_jsons, rx_jsons, cm_jsons, ref_jsons],
          follows_by_iso: follows_by_iso,
          follows_total: follows_total,
          window: [start_iso, end_iso, weekly, weekly_start_iso, cutoff_iso],
          top_referrers: 20,
          top_contributors_json: "[]",
          # `ratio` is a Float, which `ForemNative.encode_json` intentionally declines,
          # so serialize the engagement payload with ActiveSupport like the service does.
          follower_engagement_json: expected_dashboard[:follower_engagement].to_json,
          start_date_floor_iso: start_iso,
        )
        expect(actual_dash_json).not_to be_nil, "iter #{i}: dashboard_json returned nil"
        expect(actual_dash_json).to eq(expected_dashboard.to_json),
                                    "iter #{i}: dashboard_json mismatch"
      end
    end
  end

  describe ".splice_stories_feed_item_json and .serialize_stories_feed_json" do
    let(:reaction_categories) do
      [
        { slug: "like", name: "Like", icon: "heart", position: 1 },
        { slug: "unicorn", name: "Unicorn", icon: "unicorn", position: 2 },
        { slug: "exploding_head", name: "Exploding Head", icon: "head", position: 3 },
        { slug: "raised_hands", name: "Raised Hands", icon: "hands", position: 4 },
        { slug: "fire", name: "Fire", icon: "fire", position: 5 },
      ]
    end

    let(:ai_labels) do
      ["Assisted by AI", "Autonomous AI", "Human-written", "Not disclosed"]
    end

    let(:legacy_serialize_item_fragment) do
      lambda do |item, comments, r_counts, categories, config|
        current_year, optimizer_mode, cf_domain, cf_dir, escape_html,
          lbl_some, lbl_auto, lbl_no, lbl_none = config

        edited_str = if item[:edited_at_sec]
                       Time.at(item[:edited_at_sec], item[:edited_at_millis] * 1000).utc.iso8601(3)
                     end

        user_hash = {
          "name" => item[:user][:name],
          "username" => item[:user][:username],
          "slug" => item[:user][:slug],
          "profile_image_90" => item[:user][:profile_image_90],
          "profile_image_url" => item[:user][:profile_image_url],
          "cached_base_subscriber?" => item[:user][:cached_base_subscriber],
          "cached_community_leader?" => item[:user][:cached_community_leader],
          "cached_base_subscriber" => item[:user][:cached_base_subscriber],
          "cached_community_leader" => item[:user][:cached_community_leader]
        }

        h = {
          "title" => item[:title],
          "path" => item[:path],
          "id" => item[:id],
          "user_id" => item[:user_id],
          "comments_count" => item[:comments_count],
          "public_reactions_count" => item[:public_reactions_count],
          "organization_id" => item[:organization_id],
          "reading_time" => item[:reading_time],
          "video_thumbnail_url" => item[:video_thumbnail_url],
          "video" => item[:video],
          "edited_at" => edited_str,
          "experience_level_rating" => item[:experience_level_rating],
          "experience_level_rating_distribution" => item[:experience_level_rating_distribution],
          "main_image_height" => item[:main_image_height],
          "type_of" => item[:type_of],
          "subforem_id" => item[:subforem_id],
          "favorited_by_user_id" => item[:favorited_by_user_id],
          "ai_disclosure_level" => item[:ai_disclosure_level],
          "user" => user_hash
        }

        if item[:organization]
          org = item[:organization]
          h["organization"] = {
            "name" => org[:name],
            "username" => org[:username],
            "slug" => org[:slug],
            "profile_image_90" => org[:profile_image_90],
            "profile_image_url" => org[:profile_image_url],
            "cached_base_subscriber?" => org[:cached_base_subscriber],
            "cached_community_leader?" => org[:cached_community_leader]
          }
        end

        h["pinned"] = item[:pinned]
        h["main_image"] = item[:main_image]
        h["tag_list"] = (item[:cached_tag_list] || "").split(", ")

        if item[:type_of] == "status"
          h["body_preview"] = item[:body_preview]
          h["title_finalized_for_feed"] = item[:title_finalized_for_feed]
          h["title_for_metadata"] = item[:title_for_metadata]
        end

        h["flare_tag"] = if item[:flare_tag]
                           {
                             "name" => item[:flare_tag][:name],
                             "bg_color_hex" => item[:flare_tag][:bg_color_hex],
                             "text_color_hex" => item[:flare_tag][:text_color_hex]
                           }
                         end
        h["class_name"] = item[:class_name]

        thumb = item[:video_thumbnail_url]
        h["cloudinary_video_url"] = if thumb.nil? || thumb.strip.empty?
                                      nil
                                    elsif thumb.start_with?("/") || thumb.include?("/agent_sessions/")
                                      thumb
                                    elsif optimizer_mode == 1
                                      is_animated = thumb.match?(/\.(gif|webp)(\?.*)?$/i)
                                      opts = { width: 880, height: nil, fit: "scale-down", gravity: "auto" }
                                      opts[:format] = "auto" unless is_animated
                                      Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
                                        .expand(domain: cf_domain, directory: cf_dir, options: opts, src: thumb).to_s
                                    else
                                      thumb
                                    end

        h["published_at_int"] = item[:published_at_int]
        h["published_timestamp"] = if item[:published] && item[:displayable_published_at_sec]
                                     Time.at(item[:displayable_published_at_sec]).utc.iso8601
                                   else
                                     ""
                                   end
        h["main_image_background_hex_color"] = item[:main_image_background_hex_color]

        cats_by_slug = categories.index_by { |c| c[:slug] }
        top_cats = r_counts
          .select { |slug, count| count.positive? && cats_by_slug.key?(slug) }
          .sort_by { |slug, count| [-count, cats_by_slug[slug][:position]] }
          .first(3)
          .map { |slug, _| cats_by_slug[slug] }
        h["public_reaction_categories"] = top_cats

        h["readable_publish_date"] = if item[:readable_publish_date_override]
                                       item[:readable_publish_date_override]
                                     elsif item[:displayable_published_at_sec]
                                       t = Time.at(item[:displayable_published_at_sec]).utc
                                       t.year == current_year ? t.strftime("%b %-d") : t.strftime("%b %-d '%y")
                                     end

        dur_parts = ActiveSupport::Duration.build(item[:video_duration_in_seconds].to_i).parts
          .reverse_merge(seconds: 0, minutes: 0, hours: 0)
        mm_ss = format("%<minutes>02d:%<seconds>02d", dur_parts)
        h["video_duration_in_minutes"] = dur_parts[:hours] < 1 ? mm_ss : format("%<hours>d:#{mm_ss}", dur_parts)
        h["ai_disclosure_label"] = case item[:ai_disclosure_level]
                                   when "some_ai" then lbl_some
                                   when "fully_autonomous" then lbl_auto
                                   when "no_ai" then lbl_no
                                   else lbl_none
                                   end

        h["top_comments"] = comments.map do |cm|
          {
            "comment_id" => cm[:comment_id],
            "user_id" => cm[:user_id],
            "published_timestamp" => cm[:created_at_sec] ? Time.at(cm[:created_at_sec]).utc.iso8601 : "",
            "published_at_int" => cm[:created_at_sec].to_i,
            "safe_processed_html" => cm[:safe_processed_html],
            "path" => cm[:path],
            "username" => cm[:username],
            "name" => cm[:name],
            "profile_image_90" => cm[:profile_image_90]
          }
        end

        h["subforem_logo"] = item[:subforem_logo]
        h["context_note"] = item[:context_note]

        ActiveSupport::JSON.encode(h, escape_html_entities: escape_html)
      end
    end

    it "splices cached JSON fragments and rejects out-of-domain inputs", :aggregate_failures do
      spliced = described_class.splice_stories_feed_item_json(
        '{"id":42,"title":"Hi"}',
        "https://dev.to/alice/hi?a=1&b=2",
        true,
        7,
        escape_html_entities: true,
      )
      expect(spliced).to eq(
        '{"id":42,"title":"Hi","url":"https://dev.to/alice/hi?a=1\u0026b=2","current_user_signed_in":true,"feed_config":7}',
      )

      expect(described_class.splice_stories_feed_item_json("{ }", "https://dev.to/a", false, nil)).to eq(
        '{ "url":"https://dev.to/a","current_user_signed_in":false,"feed_config":null}',
      )
      expect(described_class.splice_stories_feed_item_json("bad", "https://dev.to/a", false, nil)).to be_nil
      expect(described_class.splice_stories_feed_item_json("[]", "https://dev.to/a", false, nil)).to be_nil
      expect(described_class.splice_stories_feed_item_json(nil, "https://dev.to/a", false, nil)).to be_nil
      expect(described_class.splice_stories_feed_item_json('{"id":1}', "https://dev.to/a", false, "bad")).to be_nil
    end

    it "returns nil for out-of-domain floats or mismatched payload dimensions", :aggregate_failures do
      config = [2026, 0, nil, "cdn-cgi", true, *ai_labels, false]
      bad_item = Array.new(53)
      bad_item[2] = 1
      bad_item[12] = Float::NAN
      bad_item[26] = false
      bad_item[34] = false
      bad_item[40] = false
      bad_item[44] = "Article"
      bad_item[45] = true
      bad_item[46] = 0

      expect(
        described_class.serialize_stories_feed_json(
          [nil, "https://dev.to/a", false, nil],
          bad_item,
          [],
          [0],
          [],
          [0],
          [],
          config,
        ),
      ).to be_nil

      # Mismatched entries stride
      expect(
        described_class.serialize_stories_feed_json(["bad"], [], [], [], [], [], [], config),
      ).to be_nil
    end

    it "matches ActiveSupport::JSON bit-for-bit across 1,000 randomized mixed cached/uncached feeds" do
      rng = Random.new(424_242)
      titles = ["Hello <World> & Rust 🚀", "Simple Title", "Line1\nLine2 \"quoted\"", "日本語タイトル", nil]
      tag_lists = ["", nil, "ruby, rails", "discuss, rust, webdev", "ai, python, go, zig"]
      ai_levels = [nil, "some_ai", "fully_autonomous", "no_ai", "not_disclosed"]
      ratings = [nil, 0.0, 0.1, 0.3, 0.0001, 5.0, 4.25, 3.3333333333333335, 9.75]
      cats_flat = reaction_categories.flat_map { |c| [c[:slug], c[:name], c[:icon], c[:position]] }

      1_000.times do |iter|
        escape_html = rng.rand(2).zero?
        optimizer_mode = rng.rand(2)
        capture_fragments = rng.rand(2).zero?
        config = [
          2026,
          optimizer_mode,
          optimizer_mode == 1 ? "media2.dev.to" : nil,
          "cdn-cgi",
          escape_html,
          *ai_labels,
          capture_fragments,
        ]

        entries_flat = []
        items_flat = []
        comments_flat = []
        comment_lens = []
        r_counts_flat = []
        r_counts_lens = []
        expected_objects = []
        expected_captured = []

        story_count = rng.rand(0..5)
        story_count.times do |s_idx|
          url = "https://dev.to/u#{s_idx}/post-#{iter}-#{s_idx}?x=1&y=2"
          signed_in = rng.rand(2).zero?
          feed_config_id = rng.rand(2).zero? ? nil : rng.rand(1..500)

          if rng.rand(3).zero?
            cached_frag = ActiveSupport::JSON.encode("id" => s_idx + 1, "title" => "Cached #{iter}-#{s_idx}")
            entries_flat.push(cached_frag, url, signed_in, feed_config_id)
            tail = { "url" => url, "current_user_signed_in" => signed_in, "feed_config" => feed_config_id }
            expected_objects << JSON.parse(cached_frag).merge(tail)
            next
          end

          is_status = rng.rand(4).zero?
          has_org = rng.rand(3).zero?
          has_flare = rng.rand(3).zero?
          has_edit = rng.rand(2).zero?
          pub_sec = rng.rand(4).zero? ? nil : rng.rand(1_700_000_000..1_795_000_000)
          edit_sec = has_edit ? rng.rand(1_700_000_000..1_795_000_000) : nil
          edit_ms = has_edit ? rng.rand(0..999) : nil
          video_thumb = rng.rand(3).zero? ? "https://example.com/thumb-#{s_idx}.jpg" : [nil, ""].sample(random: rng)
          override_date = rng.rand(5).zero? ? "25 nov." : nil

          user_data = {
            name: ["Alice <Dev>", "Bob", nil].sample(random: rng),
            username: "user#{s_idx}",
            slug: "user#{s_idx}",
            profile_image_90: "https://img.example/u#{s_idx}-90.png",
            profile_image_url: "https://img.example/u#{s_idx}.png",
            cached_base_subscriber: [true, false, nil].sample(random: rng),
            cached_community_leader: [true, false, nil].sample(random: rng)
          }
          org_data = if has_org
                       {
                         name: "Org & Co",
                         username: "org#{s_idx}",
                         slug: "org#{s_idx}",
                         profile_image_90: nil,
                         profile_image_url: "https://img.example/org.png",
                         cached_base_subscriber: [true, false, nil].sample(random: rng),
                         cached_community_leader: [true, false, nil].sample(random: rng)
                       }
                     end
          flare_data = if has_flare
                         { name: "discuss", bg_color_hex: "#000000", text_color_hex: "#ffffff" }
                       end

          item = {
            title: titles.sample(random: rng),
            path: "/user#{s_idx}/post-#{s_idx}",
            id: (iter * 10) + s_idx + 1,
            user_id: s_idx + 100,
            comments_count: rng.rand(0..5),
            public_reactions_count: rng.rand(0..50),
            organization_id: has_org ? 50 + s_idx : nil,
            reading_time: rng.rand(1..15),
            video_thumbnail_url: video_thumb,
            video: rng.rand(4).zero? ? "https://video.example/v.m3u8" : nil,
            edited_at_sec: edit_sec,
            edited_at_millis: edit_ms,
            experience_level_rating: ratings.sample(random: rng),
            experience_level_rating_distribution: ratings.sample(random: rng),
            main_image_height: 420,
            type_of: is_status ? "status" : "full_post",
            subforem_id: rng.rand(2).zero? ? 1 : nil,
            favorited_by_user_id: rng.rand(3).zero? ? 99 : nil,
            ai_disclosure_level: ai_levels.sample(random: rng),
            user: user_data,
            organization: org_data,
            pinned: rng.rand(5).zero?,
            main_image: rng.rand(2).zero? ? "https://img.example/cover.png" : nil,
            cached_tag_list: tag_lists.sample(random: rng),
            body_preview: is_status ? "<p>Status &amp; preview</p>" : nil,
            title_finalized_for_feed: is_status ? "Finalized <span>title</span>" : nil,
            title_for_metadata: is_status ? "Meta title" : nil,
            flare_tag: flare_data,
            class_name: "Article",
            published: rng.rand(5) != 0,
            published_at_int: pub_sec.to_i,
            displayable_published_at_sec: pub_sec,
            main_image_background_hex_color: "#dddddd",
            readable_publish_date_override: override_date,
            video_duration_in_seconds: rng.rand(0..7500),
            subforem_logo: rng.rand(2).zero? ? "https://img.example/logo.png" : nil,
            context_note: rng.rand(4).zero? ? "<p>Context note</p>" : nil
          }

          item_comments = Array.new(rng.rand(0..3)) do |c_idx|
            {
              comment_id: 1000 + c_idx,
              user_id: 200 + c_idx,
              created_at_sec: rng.rand(4).zero? ? nil : rng.rand(1_700_000_000..1_795_000_000),
              safe_processed_html: "<p>Comment #{c_idx} & <tag></p>",
              path: "/c#{c_idx}/comment/ab#{c_idx}",
              username: "commenter#{c_idx}",
              name: "Commenter #{c_idx}",
              profile_image_90: "https://img.example/c#{c_idx}.png"
            }
          end

          item_r_counts = reaction_categories.sample(rng.rand(0..5), random: rng).map do |cat|
            [cat[:slug], rng.rand(0..20)]
          end

          entries_flat.push(nil, url, signed_in, feed_config_id)
          items_flat.push(
            item[:title], item[:path], item[:id], item[:user_id], item[:comments_count],
            item[:public_reactions_count], item[:organization_id], item[:reading_time],
            item[:video_thumbnail_url], item[:video], item[:edited_at_sec], item[:edited_at_millis],
            item[:experience_level_rating], item[:experience_level_rating_distribution],
            item[:main_image_height], item[:type_of], item[:subforem_id],
            item[:favorited_by_user_id], item[:ai_disclosure_level],
            user_data[:name], user_data[:username], user_data[:slug],
            user_data[:profile_image_90], user_data[:profile_image_url],
            user_data[:cached_base_subscriber], user_data[:cached_community_leader],
            has_org,
            org_data&.[](:name), org_data&.[](:username), org_data&.[](:slug),
            org_data&.[](:profile_image_90), org_data&.[](:profile_image_url),
            org_data&.[](:cached_base_subscriber), org_data&.[](:cached_community_leader),
            item[:pinned], item[:main_image], item[:cached_tag_list],
            item[:body_preview], item[:title_finalized_for_feed], item[:title_for_metadata],
            has_flare, flare_data&.[](:name), flare_data&.[](:bg_color_hex), flare_data&.[](:text_color_hex),
            item[:class_name], item[:published], item[:published_at_int],
            item[:displayable_published_at_sec], item[:main_image_background_hex_color],
            item[:readable_publish_date_override], item[:video_duration_in_seconds],
            item[:subforem_logo], item[:context_note]
          )

          item_comments.each do |cm|
            comments_flat.push(
              cm[:comment_id], cm[:user_id], cm[:created_at_sec], cm[:safe_processed_html],
              cm[:path], cm[:username], cm[:name], cm[:profile_image_90]
            )
          end
          comment_lens << item_comments.size

          item_r_counts.each { |slug, cnt| r_counts_flat.push(slug, cnt) }
          r_counts_lens << item_r_counts.size

          expected_frag = legacy_serialize_item_fragment.call(
            item, item_comments, item_r_counts, reaction_categories, config
          )
          expected_captured << expected_frag if capture_fragments
          tail = { "url" => url, "current_user_signed_in" => signed_in, "feed_config" => feed_config_id }
          expected_objects << JSON.parse(expected_frag).merge(tail)
        end

        result = described_class.serialize_stories_feed_json(
          entries_flat,
          items_flat,
          comments_flat,
          comment_lens,
          r_counts_flat,
          r_counts_lens,
          cats_flat,
          config,
        )
        expect(result).not_to be_nil, "iter #{iter}: serialize_stories_feed_json returned nil"
        actual_json, actual_captured = result

        expect(JSON.parse(actual_json)).to eq(expected_objects), "iter #{iter}: JSON structure mismatch"
        expect(actual_captured).to eq(expected_captured), "iter #{iter}: captured fragments bit-for-bit mismatch"
      end
    end
  end

  describe ".gsub_literal" do
    let(:fuzz_alphabet) do
      ["a", "b", ".", "/", "-", "é", "🎉", "日", "\\", "<", ">", "\"", "'", " ", "\n", "%2F",
       "media2.dev.to", "media.dev.to", "https://"]
    end

    # `[].join` is US-ASCII (deferred to Ruby); database strings are always UTF-8.
    def random_fuzz_string(rng, max_tokens)
      Array.new(rng.rand(0..max_tokens)) { fuzz_alphabet.sample(random: rng) }.join.encode(Encoding::UTF_8)
    end

    it "returns the receiver itself (no copy) when the needle does not occur" do
      html = +"<p>No images here</p>"
      expect(described_class.gsub_literal(html, "media2.dev.to", "media.dev.to")).to equal(html)
      expect(described_class.gsub_literal(+"", "media2.dev.to", "media.dev.to")).to eq("")
    end

    it "matches String#gsub for literal replacements, including encoding" do
      [
        ["<img src='https://media2.dev.to/a.png'><img src='https://media2.dev.to/b.png'>", "media2.dev.to",
         "media.dev.to"],
        %w[aaaa aa b],
        %w[aaa aa b],
        %w[abab ab ab],
        ["xx", "x", ""],
        ["héllo 🎉 old 日本 old", "old", "nëw"],
        ["🎉🎉", "🎉", "x"],
        ["a.b.c", ".", "*"],
        ["a\\b", "\\", "/"],
        ["a+b(c)", "+b(", "?"],
        ["$1 \\0", "$1", "$2"],
      ].each do |haystack, needle, replacement|
        expected = haystack.gsub(needle, replacement)
        actual = described_class.gsub_literal(haystack, needle, replacement)
        expect(actual).to eq(expected)
        expect(actual.encoding).to eq(expected.encoding)
        expect(actual).not_to be_frozen
      end
    end

    it "returns nil for non-String arguments, empty needles, and backslash replacements" do
      expect(described_class.gsub_literal(nil, "a", "b")).to be_nil
      expect(described_class.gsub_literal("abc", nil, "b")).to be_nil
      expect(described_class.gsub_literal("abc", :b, "x")).to be_nil
      expect(described_class.gsub_literal("abc", /b/, "x")).to be_nil
      expect(described_class.gsub_literal("abc", "", "x")).to be_nil
      expect(described_class.gsub_literal("abc", "b", "\\0")).to be_nil
      expect(described_class.gsub_literal("abc", "b", "\\\\")).to be_nil
    end

    it "returns nil for String subclasses and non-UTF-8 or invalid strings" do
      expect(described_class.gsub_literal(ActiveSupport::SafeBuffer.new("abc"), "b", "x")).to be_nil
      expect(described_class.gsub_literal("abc".b, "b", "x")).to be_nil
      expect(described_class.gsub_literal("abc".encode("US-ASCII"), "b", "x")).to be_nil
      expect(described_class.gsub_literal("abc".encode("UTF-16LE"), "b", "x")).to be_nil
      expect(described_class.gsub_literal((+"\xFFabc").force_encoding(Encoding::UTF_8), "a", "x")).to be_nil
      expect(described_class.gsub_literal("abc", "b".encode("UTF-16LE"), "x")).to be_nil
    end

    it "matches String#gsub across 1,000 seeded random inputs" do
      rng = Random.new(424_242)

      1_000.times do |iter|
        haystack = random_fuzz_string(rng, 40)
        needle = if rng.rand(3).zero? && !haystack.empty?
                   haystack[rng.rand(haystack.length), rng.rand(1..8)]
                 else
                   random_fuzz_string(rng, 3)
                 end
        replacement = random_fuzz_string(rng, 3)
        actual = described_class.gsub_literal(haystack, needle, replacement)

        if needle.empty? || replacement.include?("\\")
          expect(actual).to be_nil, "iter #{iter}: expected a deferral for #{[haystack, needle, replacement].inspect}"
        else
          expected = haystack.gsub(needle, replacement)
          expect(actual).to eq(expected), "iter #{iter}: #{[haystack, needle, replacement].inspect}"
          expect(actual.encoding).to eq(expected.encoding)
          expect(actual).to equal(haystack) unless haystack.include?(needle)
        end
      end
    end
  end

  describe "ProcessedHtmlFinalizable (ForemNative.gsub_literal)" do
    let(:legacy_rewrite) do
      lambda do |html, prior, current|
        prior.blank? || current.blank? ? html : html.gsub(prior, current)
      end
    end

    def stub_cloudflare_domains(prior, current)
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(prior)
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(current)
    end

    it "matches the legacy gsub rewrite across 1,000 seeded documents and domain configurations" do
      rng = Random.new(424_242)
      domains = [nil, "", " ", "media2.dev.to", "media.dev.to", "https://old.cdn.com", "cdn\\0", "日本.example"]
      fragments = ["<p>Hello 🎉 world</p>\n", "<img src=\"https://media2.dev.to/a.png\">",
                   "<a href='https://old.cdn.com/x'>x</a>", "<code>media.dev.to\\1</code>", "日本.example/é", "\r\n"]

      1_000.times do |iter|
        prior = domains.sample(random: rng)
        current = domains.sample(random: rng)
        html = Array.new(rng.rand(0..12)) { fragments.sample(random: rng) }.join
        stub_cloudflare_domains(prior, current)

        actual = ProcessedHtmlFinalizable.rewrite_cloudflare_images_domain(html)
        expected = legacy_rewrite.call(html, prior, current)
        expect(actual).to eq(expected), "iter #{iter}: #{[html, prior, current].inspect}"
        expect(actual.encoding).to eq(expected.encoding)
      end
    end

    it "falls back to String#gsub (and its errors) outside the native domain" do
      stub_cloudflare_domains("old.example", "new\\0")
      expect(ProcessedHtmlFinalizable.rewrite_cloudflare_images_domain("a old.example b"))
        .to eq("a old.example b".gsub("old.example", "new\\0"))

      stub_cloudflare_domains("old.example", "new.example")
      expect { ProcessedHtmlFinalizable.rewrite_cloudflare_images_domain(nil) }.to raise_error(NoMethodError)
    end
  end

  describe "search results streaming JSON serializers" do
    require "active_support/json"

    let(:legacy_readable_date) do
      lambda do |epoch_sec, current_year|
        return if epoch_sec.nil?

        t = Time.at(epoch_sec).utc
        t.year == current_year ? t.strftime("%b %-d") : t.strftime("%b %-d '%y")
      end
    end

    let(:legacy_iso8601_millis) do
      lambda do |epoch_sec, millis|
        return if epoch_sec.nil?

        t = Time.at(epoch_sec).utc
        "#{t.strftime('%Y-%m-%dT%H:%M:%S')}.#{millis.to_s.rjust(3, '0')}Z"
      end
    end

    let(:encode_json) do
      lambda do |obj, escape_html:|
        ActiveSupport::JSON.encode(obj, escape_html_entities: escape_html)
      end
    end

    it "returns nil on out-of-domain inputs across all search serializers", :aggregate_failures do
      expect(described_class.serialize_search_reading_list_json([1, 2], [], 0, 2025)).to be_nil
      expect(described_class.serialize_search_reading_list_json([1, 2, "/a", nil, nil, 1, nil, "t", 5], [], 1,
                                                                2025)).to be_nil
      expect(described_class.serialize_search_comments_json([1, 2], [], 2025)).to be_nil
      expect(described_class.serialize_search_comments_json([-1, 0, "b", false, nil, 0, 1_700_000_000, 0, "t", -1],
                                                            [], 2025)).to be_nil
      expect(described_class.serialize_search_comments_json([1, 0, "b", false, nil, 0, 1_700_000_000, 1000, "t", -1],
                                                            [], 2025)).to be_nil
      expect(described_class.serialize_search_organizations_json([1, "only_two"])).to be_nil
      expect(described_class.serialize_search_podcast_episodes_json([1, "bad"])).to be_nil
      expect(described_class.serialize_search_tags_json([1, "bad"])).to be_nil
      expect(described_class.serialize_search_users_json([1, "bad"])).to be_nil
      expect(described_class.serialize_search_usernames_json([1, "bad"])).to be_nil
      binary = "abc\xFF".b
      expect(described_class.serialize_search_usernames_json([1, binary, nil, "u"])).to be_nil
    end

    it "matches ActiveSupport::JSON bit-for-bit across 1,000 randomized payloads for all 7 search serializers" do
      rng = Random.new(424_242)
      text_pool = [
        nil, "", "plain", "Hello <world> & \"quotes\"", "Emoji 🎉 日本語",
        "line1\nline2\r\n\t\\slash", "<b>highlighted</b>", "ruby, rails, ", "rust, , webdev, "
      ]
      url_pool = [nil, "", "/uploads/img.png", "https://cdn.example.com/a?x=1&y=2"]
      slug_pool = [nil, "", "dev-pod", "my_slug-1", "a/b"]

      1_000.times do |iter|
        escape_html = iter.even?
        current_year = rng.rand(2020..2026)

        # 1. Reading list
        user_count = rng.rand(1..3)
        users_ruby = Array.new(user_count) do |u|
          {
            name: text_pool.sample(random: rng),
            profile_image_90: url_pool.sample(random: rng),
            username: "user_#{u}_#{rng.rand(100)}"
          }
        end
        users_flat = users_ruby.flat_map { |u| [u[:name], u[:profile_image_90], u[:username]] }
        rl_items_ruby = Array.new(rng.rand(0..4)) do
          uidx = rng.rand(0...user_count)
          pub = rng.rand < 0.7 ? rng.rand(1_577_836_800..1_798_761_600) : nil
          cross = rng.rand < 0.3 ? rng.rand(1_577_836_800..1_798_761_600) : nil
          raw_tags = text_pool.sample(random: rng)
          tags = raw_tags.to_s.split(", ")
          {
            reaction_id: rng.rand(1..10_000),
            reaction_user_id: rng.rand(1..1_000),
            path: url_pool.sample(random: rng),
            pub: pub,
            cross: cross,
            reading_time: rng.rand < 0.8 ? rng.rand(0..30) : nil,
            raw_tags: raw_tags,
            tags: tags,
            title: text_pool.sample(random: rng),
            uidx: uidx
          }
        end
        rl_flat = rl_items_ruby.flat_map do |it|
          [it[:reaction_id], it[:reaction_user_id], it[:path], it[:pub], it[:cross],
           it[:reading_time], it[:raw_tags], it[:title], it[:uidx]]
        end
        total = rng.rand(0..500)
        rl_expected = encode_json.call(
          {
            result: rl_items_ruby.map do |it|
              {
                id: it[:reaction_id],
                user_id: it[:reaction_user_id],
                reactable: {
                  path: it[:path],
                  readable_publish_date_string: legacy_readable_date.call(it[:cross] || it[:pub], current_year),
                  reading_time: it[:reading_time],
                  tag_list: it[:tags],
                  tags: it[:tags].map { |t| { name: t } },
                  title: it[:title],
                  user: users_ruby[it[:uidx]]
                }
              }
            end,
            total: total
          },
          escape_html: escape_html,
        )
        rl_actual = described_class.serialize_search_reading_list_json(
          rl_flat, users_flat, total, current_year, escape_html: escape_html
        )
        expect(rl_actual).to eq(rl_expected), "reading_list iter #{iter}"

        # 2. Comments
        comments_ruby = Array.new(rng.rand(0..4)) do
          has_user = rng.rand < 0.8
          uidx = has_user ? rng.rand(0...user_count) : -1
          has_hl = rng.rand < 0.5
          {
            id: rng.rand(0..100_000),
            prc: rng.rand(0..500),
            body: text_pool.sample(random: rng),
            has_hl: has_hl,
            hl: has_hl ? text_pool.sample(random: rng) : nil,
            score: rng.rand < 0.8 ? rng.rand(-50..500) : nil,
            sec: rng.rand(1_577_836_800..1_798_761_600),
            millis: rng.rand(0..999),
            title: text_pool.sample(random: rng),
            uidx: uidx
          }
        end
        comments_flat = comments_ruby.flat_map do |c|
          [c[:id], c[:prc], c[:body], c[:has_hl], c[:hl], c[:score], c[:sec], c[:millis], c[:title], c[:uidx]]
        end
        comments_expected = encode_json.call(
          {
            result: comments_ruby.map do |c|
              u = c[:uidx] >= 0 ? users_ruby[c[:uidx]] : nil
              {
                id: "comment_#{c[:id]}",
                path: u ? "/#{u[:username]}/comment/#{c[:id].to_s(26)}" : "/404.html",
                public_reactions_count: c[:prc],
                body_text: c[:body],
                class_name: "Comment",
                highlight: { body_text: c[:has_hl] ? [c[:hl]] : [] },
                hotness_score: c[:score],
                published: true,
                published_at: legacy_iso8601_millis.call(c[:sec], c[:millis]),
                readable_publish_date_string: legacy_readable_date.call(c[:sec], current_year),
                title: c[:title],
                user: u || {}
              }
            end
          },
          escape_html: escape_html,
        )
        comments_actual = described_class.serialize_search_comments_json(
          comments_flat, users_flat, current_year, escape_html: escape_html
        )
        expect(comments_actual).to eq(comments_expected), "comments iter #{iter}"

        # 3. Organizations
        orgs_ruby = Array.new(rng.rand(0..3)) do
          {
            id: rng.rand(1..10_000),
            name: text_pool.sample(random: rng),
            summary: text_pool.sample(random: rng),
            profile_image_url: url_pool.sample(random: rng),
            twitter_username: slug_pool.sample(random: rng),
            slug: slug_pool.sample(random: rng)
          }
        end
        orgs_flat = orgs_ruby.flat_map do |o|
          [o[:id], o[:name], o[:summary], o[:profile_image_url], o[:twitter_username], o[:slug]]
        end
        orgs_expected = encode_json.call(
          {
            result: orgs_ruby.map do |o|
              {
                class_name: "Organization",
                id: o[:id],
                name: o[:name],
                summary: o[:summary],
                profile_image: { url: o[:profile_image_url] },
                twitter_username: o[:twitter_username],
                slug: o[:slug]
              }
            end
          },
          escape_html: escape_html,
        )
        expect(described_class.serialize_search_organizations_json(orgs_flat, escape_html: escape_html))
          .to eq(orgs_expected), "orgs iter #{iter}"

        # 4. Podcast episodes
        eps_ruby = Array.new(rng.rand(0..3)) do
          pub = rng.rand < 0.8 ? rng.rand(1_577_836_800..1_798_761_600) : nil
          {
            id: rng.rand(1..10_000),
            body: text_pool.sample(random: rng),
            comments_count: rng.rand < 0.8 ? rng.rand(0..50) : nil,
            slug: slug_pool.sample(random: rng),
            podcast_slug: slug_pool.sample(random: rng),
            pub_sec: pub,
            pub_millis: pub ? rng.rand(0..999) : 0,
            quote: text_pool.sample(random: rng),
            reactions_count: rng.rand < 0.8 ? rng.rand(0..50) : nil,
            subtitle: text_pool.sample(random: rng),
            summary: text_pool.sample(random: rng),
            title: text_pool.sample(random: rng),
            website_url: url_pool.sample(random: rng),
            image_url: url_pool.sample(random: rng)
          }
        end
        eps_flat = eps_ruby.flat_map do |e|
          [e[:id], e[:body], e[:comments_count], e[:slug], e[:podcast_slug], e[:pub_sec], e[:pub_millis],
           e[:quote], e[:reactions_count], e[:subtitle], e[:summary], e[:title], e[:website_url], e[:image_url]]
        end
        eps_expected = encode_json.call(
          {
            result: eps_ruby.map do |e|
              {
                id: "podcast_episode_#{e[:id]}",
                body_text: e[:body],
                comments_count: e[:comments_count],
                path: e[:podcast_slug] ? "/#{e[:podcast_slug]}/#{e[:slug]}" : nil,
                published_at: legacy_iso8601_millis.call(e[:pub_sec], e[:pub_millis]),
                quote: e[:quote],
                reactions_count: e[:reactions_count],
                subtitle: e[:subtitle],
                summary: e[:summary],
                title: e[:title],
                website_url: e[:website_url],
                class_name: "PodcastEpisode",
                highlight: { body_text: [] },
                hotness_score: 0,
                main_image: e[:image_url],
                podcast: { slug: e[:podcast_slug], image_url: e[:image_url], title: e[:title] },
                public_reactions_count: 0,
                published: true,
                search_score: 0,
                slug: e[:podcast_slug],
                user: {}
              }
            end
          },
          escape_html: escape_html,
        )
        expect(described_class.serialize_search_podcast_episodes_json(eps_flat, escape_html: escape_html))
          .to eq(eps_expected), "podcast_episodes iter #{iter}"

        # 5. Tags
        tags_ruby = Array.new(rng.rand(0..3)) do
          has_badge = rng.rand < 0.5
          {
            id: rng.rand(1..10_000),
            name: slug_pool.sample(random: rng),
            hotness_score: rng.rand < 0.8 ? rng.rand(0..1000) : nil,
            supported: [true, false, nil].sample(random: rng),
            short_summary: text_pool.sample(random: rng),
            rules_html: text_pool.sample(random: rng),
            bg_color_hex: [nil, "#000000", "#dea584"].sample(random: rng),
            has_badge: has_badge,
            badge_image_url: has_badge ? url_pool.sample(random: rng) : nil
          }
        end
        tags_flat = tags_ruby.flat_map do |t|
          [t[:id], t[:name], t[:hotness_score], t[:supported], t[:short_summary],
           t[:rules_html], t[:bg_color_hex], t[:has_badge], t[:badge_image_url]]
        end
        tags_expected = encode_json.call(
          {
            result: tags_ruby.map do |t|
              {
                class_name: "Tag",
                id: t[:id],
                name: t[:name],
                hotness_score: t[:hotness_score],
                supported: t[:supported],
                short_summary: t[:short_summary],
                rules_html: t[:rules_html],
                bg_color_hex: t[:bg_color_hex],
                badge: t[:has_badge] ? { badge_image: { url: t[:badge_image_url] } } : nil
              }
            end
          },
          escape_html: escape_html,
        )
        expect(described_class.serialize_search_tags_json(tags_flat, escape_html: escape_html))
          .to eq(tags_expected), "tags iter #{iter}"

        # 6 & 7. Users & Usernames
        search_users_ruby = Array.new(rng.rand(0..4)) do |idx|
          {
            id: rng.rand(1..10_000),
            name: text_pool.sample(random: rng),
            profile_image_90: url_pool.sample(random: rng),
            username: rng.rand < 0.9 ? "u#{idx}_#{rng.rand(99)}" : nil
          }
        end
        search_users_flat = search_users_ruby.flat_map { |u| [u[:id], u[:name], u[:profile_image_90], u[:username]] }

        users_expected = encode_json.call(
          {
            result: search_users_ruby.map do |u|
              {
                class_name: "User",
                id: u[:id],
                path: "/#{u[:username]}",
                title: u[:name],
                user: { name: u[:username], profile_image_90: u[:profile_image_90], username: u[:username] }
              }
            end
          },
          escape_html: escape_html,
        )
        expect(described_class.serialize_search_users_json(search_users_flat, escape_html: escape_html))
          .to eq(users_expected), "users iter #{iter}"

        usernames_expected = encode_json.call(
          { result: search_users_ruby },
          escape_html: escape_html,
        )
        expect(described_class.serialize_search_usernames_json(search_users_flat, escape_html: escape_html))
          .to eq(usernames_expected), "usernames iter #{iter}"
      end
    end
  end

  describe "Notifications bulk upsert SQL & JSON payload kernels" do
    let(:encode_active_support_json) do
      lambda do |obj|
        require "active_support/json"
        ActiveSupport::JSON.encode(obj, escape_html_entities: true)
      end
    end

    let(:legacy_bulk_upsert_sql) do
      lambda do |user_ids:, notifiable_id:, notifiable_type:, subforem_id:, action:, json_data:, now:, returning_id:|
        quote_str = ->(s) { "'#{s.gsub("'", "''")}'" }
        ts = now.utc.strftime("%Y-%m-%d %H:%M:%S")
        ts = "#{ts}.#{format('%06d', now.utc.usec)}" if now.utc.usec.positive?
        quoted_ts = "'#{ts}'"
        deduped_ids = user_ids.uniq

        conflict_clause = if action
                            'ON CONFLICT ("user_id","notifiable_id","notifiable_type","action") ' \
                              'WHERE (action IS NOT NULL) DO UPDATE SET ' \
                              '"subforem_id"=excluded."subforem_id","json_data"=excluded."json_data",' \
                              '"created_at"=excluded."created_at","notified_at"=excluded."notified_at",' \
                              '"updated_at"=excluded."updated_at"'
                          else
                            'ON CONFLICT ("user_id","notifiable_id","notifiable_type") ' \
                              'WHERE (action IS NULL) DO UPDATE SET ' \
                              '"subforem_id"=excluded."subforem_id","action"=excluded."action",' \
                              '"json_data"=excluded."json_data","created_at"=excluded."created_at",' \
                              '"notified_at"=excluded."notified_at","updated_at"=excluded."updated_at"'
                          end

        sql = "INSERT INTO \"notifications\" (\"user_id\",\"notifiable_id\",\"notifiable_type\"," \
              "\"subforem_id\",\"action\",\"json_data\",\"created_at\",\"notified_at\",\"updated_at\") " \
              "SELECT u_id, #{notifiable_id}, #{quote_str.call(notifiable_type)}, " \
              "#{subforem_id.nil? ? 'NULL' : subforem_id}, #{action.nil? ? 'NULL' : quote_str.call(action)}, " \
              "#{quote_str.call(json_data)}::jsonb, #{quoted_ts}, #{quoted_ts}, #{quoted_ts} " \
              "FROM unnest(ARRAY[#{deduped_ids.join(',')}]::bigint[]) AS u_id #{conflict_clause}"
        sql = "#{sql} RETURNING \"id\"" if returning_id
        sql
      end
    end

    it "returns nil for out-of-domain inputs so callers transparently fall back to legacy Ruby", :aggregate_failures do
      valid_user = [1, "Ada", "ada", "/ada", nil, 0, 1_700_000_000, 0]
      valid_article = [10, "ruby", "Title", "/ada/title", 1_700_000_000, 0, 1_700_000_000, 0, "Nov 14", 3]

      expect(described_class.build_notification_bulk_upsert_sql(
               [], 10, "Article", 1, "Published", "{}", 1_700_000_000, 0
             )).to be_nil
      expect(described_class.build_notification_bulk_upsert_sql(
               [1, 0], 10, "Article", 1, "Published", "{}", 1_700_000_000, 0
             )).to be_nil
      expect(described_class.build_notification_bulk_upsert_sql(
               [1], 10, "Article", 1, "   ", "{}", 1_700_000_000, 0
             )).to be_nil
      expect(described_class.build_notification_bulk_upsert_sql(
               [1], 10, "Article", 1, "\u00A0", "{}", 1_700_000_000, 0
             )).to be_nil
      expect(described_class.build_article_notification_bulk_upsert_sql(
               [1], "Article", 1, "\u3000", valid_user, valid_article, nil, 1_700_000_000, 0
             )).to be_nil
      expect(described_class.build_notification_bulk_upsert_sql(
               [1], 10, "Article", 1, "Published", "{\"a\":\"\0\"}", 1_700_000_000, 0
             )).to be_nil
      expect(described_class.build_article_notification_bulk_upsert_sql(
               [], "Article", 1, "Published", valid_user, valid_article, nil, 1_700_000_000, 0
             )).to be_nil
      expect(described_class.serialize_article_notification_json(
               [1, "Ada", "ada", "/ada", nil, 0, 1_700_000_000, 1000], valid_article, nil
             )).to be_nil
      expect(described_class.serialize_article_notification_json(
               valid_user, valid_article, [1, 2]
             )).to be_nil

      # Ruby `Module#name` returns a US-ASCII string; verify US-ASCII notifiable_type is accepted.
      ascii_type = "Article".encode(Encoding::US_ASCII)
      expect(described_class.build_article_notification_bulk_upsert_sql(
               [1, 2], ascii_type, 1, "Published", valid_user, valid_article, nil, 1_700_000_000, 0
             )).to include("unnest(ARRAY[1,2]::bigint[])")
    end

    it "matches ActiveSupport::JSON.encode and legacy bulk upsert SQL across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      text_pool = [
        nil, "", "Plain Title", "It's <fast> & \"clean\" \\ slash",
        "Emoji 🚀 & 日本語 café", "Line1\nLine2\tTab", "\u2028\u2029sep",
        "O'Reilly's Guide to 'PostgreSQL' & JSONB"
      ]
      tag_list_pool = [
        nil, "", "ruby", "ruby, rust, performance", ", ruby, ", "a, b, , c, ",
        "tag<1>, tag&2, \"quoted\""
      ]
      action_pool = [nil, "Published", "CoAuthor", "Custom'Action"]

      rand_utc_time = -> { Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999_999), :usec).utc }

      1_000.times do |iter|
        user_created = rng.rand < 0.85 ? rand_utc_time.call : nil
        art_updated = rng.rand < 0.9 ? rand_utc_time.call : nil
        art_published = rng.rand < 0.85 ? rand_utc_time.call : nil
        now = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand < 0.2 ? 0 : rng.rand(1..999_999), :usec).utc

        user_id = rng.rand(1..100_000)
        user_name = text_pool.sample(random: rng)
        user_username = "user_#{rng.rand(1..9999)}"
        user_path = "/#{user_username}"
        user_img = rng.rand < 0.8 ? "https://cdn.example.com/#{user_username}.png" : nil
        user_comments_count = rng.rand(0..500)

        art_id = rng.rand(1..1_000_000)
        art_tag_list = tag_list_pool.sample(random: rng)
        art_title = text_pool.sample(random: rng)
        art_path = "/#{user_username}/slug-#{iter}"
        art_rpd = rng.rand < 0.9 ? "Nov 14" : ""
        art_rt = rng.rand(0..45)

        has_org = rng.rand < 0.5
        org_fields = if has_org
                       [
                         rng.rand(1..50_000),
                         text_pool.sample(random: rng),
                         "org-#{iter}",
                         "/org-#{iter}",
                         rng.rand < 0.7 ? "https://cdn.example.com/org-#{iter}.png" : nil,
                       ]
                     end

        user_fields = [
          user_id, user_name, user_username, user_path, user_img, user_comments_count,
          user_created&.tv_sec, user_created ? (user_created.nsec / 1_000_000) : nil
        ]
        article_fields = [
          art_id, art_tag_list, art_title, art_path,
          art_updated&.tv_sec, art_updated ? (art_updated.nsec / 1_000_000) : nil,
          art_published&.tv_sec, art_published ? (art_published.nsec / 1_000_000) : nil,
          art_rpd, art_rt
        ]

        ruby_hash = {
          user: {
            id: user_id,
            class: { name: "User" },
            name: user_name,
            username: user_username,
            path: user_path,
            profile_image_90: user_img,
            comments_count: user_comments_count,
            created_at: user_created
          },
          article: {
            id: art_id,
            cached_tag_list_array: (art_tag_list || "").split(", "),
            class: { name: "Article" },
            title: art_title,
            path: art_path,
            updated_at: art_updated,
            published_at: art_published,
            readable_publish_date: art_rpd,
            reading_time: art_rt
          }
        }
        if org_fields
          ruby_hash[:organization] = {
            id: org_fields[0],
            class: { name: "Organization" },
            name: org_fields[1],
            slug: org_fields[2],
            path: org_fields[3],
            profile_image_90: org_fields[4]
          }
        end

        expected_json = encode_active_support_json.call(ruby_hash)
        actual_json = described_class.serialize_article_notification_json(user_fields, article_fields, org_fields)
        expect(actual_json).to eq(expected_json), "json iter #{iter}"

        # Include occasional duplicate user_ids to verify order-preserving deduplication
        raw_ids = Array.new(rng.rand(1..12)) { rng.rand(1..20) }
        subforem_id = rng.rand < 0.7 ? rng.rand(1..5) : nil
        action = action_pool.sample(random: rng)
        returning_id = rng.rand < 0.5

        expected_sql = legacy_bulk_upsert_sql.call(
          user_ids: raw_ids,
          notifiable_id: art_id,
          notifiable_type: "Article",
          subforem_id: subforem_id,
          action: action,
          json_data: expected_json,
          now: now,
          returning_id: returning_id,
        )

        tier1_sql = described_class.build_notification_bulk_upsert_sql(
          raw_ids, art_id, "Article", subforem_id, action, expected_json,
          now.tv_sec, now.usec, returning_id: returning_id
        )
        expect(tier1_sql).to eq(expected_sql), "tier1 sql iter #{iter}"

        tier2_sql = described_class.build_article_notification_bulk_upsert_sql(
          raw_ids, "Article", subforem_id, action, user_fields, article_fields, org_fields,
          now.tv_sec, now.usec, returning_id: returning_id
        )
        expect(tier2_sql).to eq(expected_sql), "tier2 sql iter #{iter}"
      end
    end
  end

  describe "ArticleActivity recompute rollup (.article_activity_rollup_json / .article_activity_recompute_sql)" do
    categories = %w[like readinglist unicorn exploding_head raised_hands fire].freeze

    # Mirrors ArticleActivity.legacy_page_views_and_referrers / .legacy_reactions /
    # comment_rows.to_h (the pre-native recompute_all! hash builders).
    def legacy_activity_rollup(page_view_rows, reaction_rows, comment_rows, categories)
      page_views = {}
      referrers = {}
      page_view_rows.each do |iso, domain, total, sum_read, logged|
        day = page_views[iso] ||= { "total" => 0, "sum_read_seconds" => 0, "logged_in_count" => 0 }
        day["total"] += total.to_i
        day["sum_read_seconds"] += sum_read.to_i
        day["logged_in_count"] += logged.to_i
        (referrers[iso] ||= {})[domain] = total.to_i
      end
      reactions = reaction_rows.each_with_object({}) do |row, hash|
        iso, total, *counts, reactor_ids = row
        values = { "total" => total.to_i }
        categories.zip(counts) { |category, count| values[category] = count.to_i }
        values["reactor_ids"] = Array(reactor_ids).map(&:to_i)
        hash[iso] = values
      end
      comments = comment_rows.to_h
      [page_views, reactions, comments, referrers,
       page_views.values.sum { |v| v["total"].to_i },
       reactions.values.sum { |v| v["total"].to_i },
       comments.values.sum(&:to_i)]
    end

    # jsonb-equivalent canonical form: ActiveSupport stringifies keys (nil -> ""), and the
    # re-generated JSON preserves key order so ordering differences are also caught.
    def canonical_json(value)
      JSON.generate(JSON.parse(value.is_a?(String) ? value : ActiveSupport::JSON.encode(value)))
    end

    def expect_rollup_parity(page_view_rows, reaction_rows, comment_rows, categories, label = nil)
      expected = legacy_activity_rollup(page_view_rows, reaction_rows, comment_rows, categories)
      actual = described_class.article_activity_rollup_json(page_view_rows, reaction_rows, comment_rows)
      expect(actual).not_to be_nil, "nil rollup #{label}"
      4.times do |i|
        expect(canonical_json(actual[i])).to eq(canonical_json(expected[i])), "doc #{i} #{label}"
      end
      expect(actual[4..]).to eq(expected[4..]), "totals #{label}"
      actual
    end

    def quoted_sql_timestamp(now)
      base = now.utc.strftime("%Y-%m-%d %H:%M:%S")
      now.usec.positive? ? format("'%<base>s.%<usec>06d'", base: base, usec: now.usec) : "'#{base}'"
    end

    def expected_recompute_sql(id, docs, totals, now)
      ts = quoted_sql_timestamp(now)
      sets = [%w[daily_page_views pv], %w[daily_reactions rx], %w[daily_comments cm], %w[daily_referrers rf]]
      set_sql = sets.map do |column, as|
        "\"#{column}\" = CASE WHEN \"article_activities\".\"#{column}\" = v.#{as} " \
          "THEN \"article_activities\".\"#{column}\" ELSE v.#{as} END"
      end.join(", ")
      literals = sets.each_with_index.map { |(_, as), i| "'#{docs[i].gsub("'", "''")}'::jsonb AS #{as}" }.join(", ")
      "UPDATE \"article_activities\" SET #{set_sql}, \"total_page_views\" = #{totals[0]}, " \
        "\"total_reactions\" = #{totals[1]}, \"total_comments\" = #{totals[2]}, " \
        "\"last_aggregated_at\" = #{ts}, \"updated_at\" = #{ts} FROM (SELECT #{literals}) AS v " \
        "WHERE \"article_activities\".\"id\" = #{id}"
    end

    it "encodes empty inputs as empty objects with zero totals" do
      expect(described_class.article_activity_rollup_json([], [], [])).to eq(["{}", "{}", "{}", "{}", 0, 0, 0])
    end

    it "matches the legacy builders for nil/empty domains, duplicates, quotes, HTML, and Unicode" do
      page_view_rows = [
        ["2026-03-01", "a.com", 3, 20, 1],
        ["2026-03-01", "b.com", 2, 50, 0],
        ["2026-03-01", nil, 1, 0, 0],
        ["2026-03-01", "", 4, 0, 0],
        ["2026-03-02", "o'neil.\"com\" <script>&", 1, 15, 1],
        ["2026-03-02", "日本語.例え.jp 😀 \\ \n\t ", 6, 0, 0],
        ["2026-03-03", "a.com", 0, 0, 0],
      ]
      reaction_rows = [
        ["2026-03-01", 3, 1, 1, 1, 0, 0, 0, [9, 7, 5]],
        ["2026-03-02", 1, 0, 0, 0, 0, 0, 1, nil],
        ["2026-03-01", 5, 5, 0, 0, 0, 0, 0, []],
      ]
      comment_rows = [["2026-03-01", 2], ["2026-03-04", 1], ["2026-03-01", 6]]

      actual = expect_rollup_parity(page_view_rows, reaction_rows, comment_rows, categories)
      expect(JSON.parse(actual[3])["2026-03-01"]).to eq("a.com" => 3, "b.com" => 2, "" => 4)
      expect(JSON.parse(actual[1]).keys).to eq(%w[2026-03-01 2026-03-02])
      expect(actual[4..]).to eq([17, 6, 7])
    end

    it "returns nil outside the fast-path domain" do
      ok_pv = [["2026-03-01", "a.com", 1, 0, 0]]
      [
        [[["2026-03-01", "a.com", 2**64, 0, 0]], [], []],
        [[["2026-03-01", "a.com", 1.5, 0, 0]], [], []],
        [[["2026-03-01", "a.com", nil, 0, 0]], [], []],
        [[["2026-03-01", "a\0.com", 1, 0, 0]], [], []],
        [[["2026-03-01", "a.com", 1, 0]], [], []],
        [[["2026-03-01", "\xFF".b, 1, 0, 0]], [], []],
        [[[:"2026-03-01", "a.com", 1, 0, 0]], [], []],
        [["not a row"], [], []],
        [[["d", nil, 2**62, 0, 0], ["d", nil, 2**62, 0, 0]], [], []],
        [ok_pv, [["2026-03-01", 1, 1, 0, 0, 0, 0, 0, ["7"]]], []],
        [ok_pv, [["2026-03-01", 1, 1, 0, 0, 0, 0, 0]], []],
        [ok_pv, [], [["2026-03-01", 2**70]]],
      ].each_with_index do |(pv, rx, cm), i|
        expect(described_class.article_activity_rollup_json(pv, rx, cm)).to be_nil, "case #{i}"
      end
      expect(described_class.article_activity_rollup_json(nil, [], [])).to be_nil

      now = Time.utc(2026, 3, 1, 12)
      expect(described_class.article_activity_recompute_sql(0, ok_pv, [], [], now.to_i, 0)).to be_nil
      expect(described_class.article_activity_recompute_sql(nil, ok_pv, [], [], now.to_i, 0)).to be_nil
      expect(described_class.article_activity_recompute_sql(1, ok_pv, [], [], now.to_i, 1_000_000)).to be_nil
      too_big = [["2026-03-01", "a.com", 2**31, 0, 0]]
      expect(described_class.article_activity_rollup_json(too_big, [], [])).not_to be_nil
      expect(described_class.article_activity_recompute_sql(1, too_big, [], [], now.to_i, 0)).to be_nil
    end

    it "builds the recompute UPDATE with quoted jsonb literals and a microsecond timestamp" do
      now = Time.utc(2026, 3, 1, 12, 0, 0, 123)
      pv = [["2026-03-01", "o'neil.com", 4, 30, 1]]
      sql = described_class.article_activity_recompute_sql(42, pv, [], [], now.to_i, now.usec)
      docs = described_class.article_activity_rollup_json(pv, [], [])
      expect(sql).to eq(expected_recompute_sql(42, docs, [4, 0, 0], now))
      expect(sql).to include(%q('{"2026-03-01":{"o''neil.com":4}}'::jsonb AS rf))
      expect(sql).to include("\"last_aggregated_at\" = '2026-03-01 12:00:00.000123'")
    end

    it "matches the legacy recompute builders across 1,000 seeded randomized inputs" do
      rng = Random.new(424_242)
      isos = Array.new(12) { |i| (Date.new(2024, 1, 1) + (i * 37)).iso8601 }
      domains = [nil, "", "dev.to", "google.com", "t.co", "o'neil.io", "<b>&amp;</b>", "\"q\"", "a\\b",
                 "日本.jp", "emoji😀.app", "line\nbreak", "tab\tx", "ünïcödé.de", " sep "]
      int = lambda do
        case rng.rand(10)
        when 0 then 0
        when 1 then -rng.rand(1..50)
        when 2 then rng.rand(1..(2**40))
        else rng.rand(1..500)
        end
      end

      1_000.times do |iter|
        page_view_rows = Array.new(rng.rand(0..40)) do
          [isos.sample(random: rng), domains.sample(random: rng), int.call, int.call, int.call]
        end
        reaction_rows = Array.new(rng.rand(0..10)) do
          ids = rng.rand < 0.15 ? nil : Array.new(rng.rand(0..8)) { rng.rand(1..(2**31)) }
          [isos.sample(random: rng), int.call, *Array.new(6) { int.call }, ids]
        end
        comment_rows = Array.new(rng.rand(0..8)) { [isos.sample(random: rng), int.call] }

        docs = expect_rollup_parity(page_view_rows, reaction_rows, comment_rows, categories, "iter #{iter}")

        id = rng.rand(1..(2**40))
        now = Time.at(rng.rand(1_600_000_000..1_900_000_000), rng.rand(0..999_999), :usec).utc
        sql = described_class.article_activity_recompute_sql(
          id, page_view_rows, reaction_rows, comment_rows, now.to_i, now.usec
        )
        if docs[4..].all? { |n| n.between?(-(2**31), (2**31) - 1) }
          expect(sql).to eq(expected_recompute_sql(id, docs, docs[4..], now)), "sql iter #{iter}"
        else
          expect(sql).to be_nil, "sql range iter #{iter}"
        end
      end
    end
  end

  describe ".article_update_score / .article_hotness_score / .article_score_aggregates_sql" do
    # Legacy oracle: the `Article#update_score` arithmetic, including the
    # ActiveModel::Type::Integer cast (`to_i rescue nil`) on every `self.score =`.
    def legacy_article_update_score(inputs)
      reaction_points, spam, user_reactions, base_subscriber, featured_count, negative_count, context_notes,
        automod, badge_sum, org_baseline, established, favorited, max_score, user_max_score, baseline_score,
        comment_sum = inputs
      cast = ->(value) { value.to_i rescue nil } # rubocop:disable Style/RescueModifier

      featured_adjustment = ([featured_count, 10].min + Math.log(featured_count + 1)).to_i
      negative_adjustment = 0
      negative_adjustment = -([negative_count, 3].min + Math.log(negative_count + 1)).to_i if negative_count.positive?
      badge_bonus = Math.sqrt(badge_sum).to_i

      score = cast.call(reaction_points + spam + user_reactions + base_subscriber + featured_adjustment +
                        negative_adjustment + context_notes + automod + badge_bonus + org_baseline + established)
      score = cast.call((score * 1.1).to_i + 10) if favorited
      accepted_max = [max_score, user_max_score].min
      accepted_max = [max_score, user_max_score].max if accepted_max.zero?
      score = baseline_score if baseline_score.positive? && score < baseline_score
      score = accepted_max if accepted_max.positive? && score > accepted_max
      comment_score = accepted_max.positive? && accepted_max < comment_sum ? accepted_max : comment_sum
      [score, comment_score]
    end

    # Legacy oracle: `BlackBox.article_hotness_score` with one `now` in UTC.
    def legacy_article_hotness_score(published_at, crossposted_at, now, our_epoch, score, comment_score, featured,
                                     favorited, cached_tag_list)
      hour = 3600
      usable_date = crossposted_at || published_at
      reaction_points = score
      bonuses = [[1, 28], [8, 81], [12, 280], [26, 795], [48, 830], [96, 930]].sum do |hours, bonus|
        usable_date > now - (hours * hour) ? bonus : 0
      end
      curation_bonus = (featured ? 200 : 0) + (favorited ? 200 : 0)
      reaction_points /= 2 if usable_date < now - (96 * hour)
      reaction_points /= 4 if usable_date < now - (168 * hour)
      reaction_points = (reaction_points * 0.8).to_i if (cached_tag_list || "").split(", ").include?("watercooler")
      article_hotness = ((published_at.to_i - our_epoch) / 1000) + ([score, 650].min * 2) +
        ([comment_score, 650].min * 2)
      article_hotness + reaction_points + bonuses + curation_bonus
    end

    def epoch_ns(time)
      (time.to_i * 1_000_000_000) + time.nsec
    end

    let(:base_inputs) { [10, 0, 0.0, 0, 0, 0, 0, 0, 0, 0, 0, false, 0, 0, 0, 3] }
    let(:our_epoch) { Time.utc(2010, 1, 1, 0, 0, 1).to_i }

    it "matches the legacy score formula on the documented spec cases" do
      cases = {
        base_inputs => [10, 3],
        base_inputs.dup.tap { |i| i[1] = -500 } => [-490, 3],
        base_inputs.dup.tap { |i| i[11] = true } => [21, 3],
        base_inputs.dup.tap { |i| i[4] = 52 } => [23, 3],
        base_inputs.dup.tap { |i| i[5] = 52 } => [4, 3],
        base_inputs.dup.tap { |i| i[8] = 16 } => [14, 3],
        base_inputs.dup.tap { |i| i[12] = 12; i[14] = 15 } => [12, 3], # rubocop:disable Style/Semicolon
        base_inputs.dup.tap { |i| i[12] = 30; i[13] = 20; i[15] = 25 } => [10, 20] # rubocop:disable Style/Semicolon
      }
      cases.each do |inputs, expected|
        expect(described_class.article_update_score(inputs)).to eq(expected)
        expect(legacy_article_update_score(inputs)).to eq(expected)
      end
    end

    it "returns nil for out-of-domain score inputs so the legacy path keeps its errors" do
      [
        base_inputs.dup.tap { |i| i[12] = nil },           # [nil, 0].min raises ArgumentError
        base_inputs.dup.tap { |i| i[8] = -4 },             # Math.sqrt(-4) raises Math::DomainError
        base_inputs.dup.tap { |i| i[0] = Float::NAN },     # cast to nil
        base_inputs.dup.tap { |i| i[0] = Float::INFINITY },
        base_inputs.dup.tap { |i| i[0] = 2**60 },
        base_inputs.dup.tap { |i| i[0] = -(2**63) },
        base_inputs.dup.tap { |i| i[15] = -(2**63) },
        base_inputs.dup.tap { |i| i[0] = BigDecimal("1.5") },
        base_inputs.dup.tap { |i| i[11] = nil },
        base_inputs.first(15),
        nil,
      ].each do |inputs|
        expect(described_class.article_update_score(inputs)).to be_nil
      end
    end

    it "matches the legacy score formula across 2,000 seeded random inputs" do
      rng = Random.new(424_242)
      2_000.times do
        float_or_int = lambda do |range|
          rng.rand < 0.5 ? rng.rand(range) : (rng.rand(range) + rng.rand).round(rng.rand(0..14))
        end
        inputs = [
          float_or_int.call(-600..3000), [0, -500].sample(random: rng), float_or_int.call(-400..50),
          [0, 0, 12, 25].sample(random: rng), rng.rand(0..120), rng.rand(0..120), rng.rand(0..6),
          [0, -10, -5, -2, 3, 15, 20, 5].sample(random: rng), rng.rand(0..500), [0, 0, 5, 40, -3].sample(random: rng),
          [0, 0, 12].sample(random: rng), rng.rand < 0.2, [0, 0, 0, 2, 25, 300].sample(random: rng),
          [0, 0, 5, 1000].sample(random: rng), [0, 0, 0, 15, 200].sample(random: rng), rng.rand(-30..6000)
        ]
        expect(described_class.article_update_score(inputs)).to eq(legacy_article_update_score(inputs)),
                                                                -> { "inputs: #{inputs.inspect}" }
      end
    end

    it "matches the legacy hotness score across 2,000 seeded random articles" do
      rng = Random.new(424_242)
      now = Time.at(1_795_000_000, rng.rand(0..999_999_999), :nsec).utc
      tag_lists = [nil, "", "watercooler", "ruby, watercooler", "watercoolers", "watercooler,ruby",
                   "日本語, watercooler", "a, , watercooler, ", " watercooler"]
      2_000.times do
        published_at = now - rng.rand(0..(3600 * 24 * 12)) - Rational(rng.rand(0..999_999), 1_000_000)
        # Probe the exact 1h/96h/168h boundaries too.
        published_at = now - ([1, 8, 12, 26, 48, 96, 168].sample(random: rng) * 3600) if rng.rand < 0.1
        crossposted_at = rng.rand < 0.2 ? published_at + rng.rand(0..(3600 * 72)) : nil
        args = [published_at, crossposted_at, now, our_epoch, rng.rand(-2000..5000), rng.rand(-100..5000),
                rng.rand < 0.3, rng.rand < 0.3, tag_lists.sample(random: rng)]
        native = described_class.article_hotness_score(
          epoch_ns(args[0]), args[1] && epoch_ns(args[1]), epoch_ns(args[2]), *args[3..]
        )
        expect(native).to eq(legacy_article_hotness_score(*args)), -> { "args: #{args.inspect}" }
      end
    end

    it "returns nil from article_hotness_score for out-of-domain inputs" do
      ns = epoch_ns(Time.now.utc)
      expect(described_class.article_hotness_score(ns, nil, ns, our_epoch, nil, 0, false, false, nil)).to be_nil
      expect(described_class.article_hotness_score(ns, nil, ns, our_epoch, 1, 0, nil, false, nil)).to be_nil
      expect(described_class.article_hotness_score(2**70, nil, ns, our_epoch, 1, 0, false, false, nil)).to be_nil
      expect(described_class.article_hotness_score(ns, nil, ns, our_epoch, 1, 0, false, false, :ruby)).to be_nil
      binary = "watercooler".b
      expect(described_class.article_hotness_score(ns, nil, ns, our_epoch, 1, 0, false, false, binary)).to be_nil
      invalid = (+"\xFF, watercooler").force_encoding(Encoding::UTF_8)
      expect(described_class.article_hotness_score(ns, nil, ns, our_epoch, 1, 0, false, false, invalid)).to be_nil
    end

    it "builds the fused aggregate SQL and rejects unsafe category slugs", :aggregate_failures do
      sql = described_class.article_score_aggregates_sql(42, 7, nil, %w[thumbsup thumbsdown vomit])
      expect(sql).to start_with("SELECT (SELECT COALESCE(SUM(\"reactions\".\"points\"), 0)")
      expect(sql).to include("\"category\" IN ('thumbsup', 'thumbsdown', 'vomit')")
      expect(sql).to include("NULL::integer AS organization_baseline_score")
      with_org = described_class.article_score_aggregates_sql(42, 7, 3, [])
      expect(with_org).to include("\"organizations\".\"id\" = 3")
      expect(with_org).to include("0.0::float8 AS privileged_reaction_points")
      expect(described_class.article_score_aggregates_sql(42, 7, nil, ["vomit'; --"])).to be_nil
      expect(described_class.article_score_aggregates_sql("42", 7, nil, [])).to be_nil
      expect(described_class.article_score_aggregates_sql(42, nil, nil, [])).to be_nil
      expect(described_class.article_score_aggregates_sql(42, 7, nil, [:vomit])).to be_nil
    end
  end

  describe ".serialize_article_json_ld, .serialize_user_json_ld, and .serialize_organization_json_ld" do
    let(:tricky_pool) do
      [
        nil,
        "",
        "   \t\n ",
        "Alice <script>alert(1)</script> & Co",
        "Line1\nLine2\r\n\"quoted\"\\slash",
        "Emoji 🚀 日本語 café \u2028sep\u2029",
        "https://dev.to/alice/post?a=1&b=2#top",
        "<p>Hello <b>world</b> &amp; friends!</p>",
        "plain_handle",
      ]
    end

    def legacy_user_json_ld(url:, twitter:, github:, website:, image:, name:, description:, escape_html:)
      same_as = [
        twitter.present? ? "https://twitter.com/#{twitter}" : nil,
        github.present? ? "https://github.com/#{github}" : nil,
        website,
      ].compact_blank
      hash = {
        "@context": "http://schema.org",
        "@type": "Person",
        mainEntityOfPage: {
          "@type": "WebPage",
          "@id": url
        },
        url: url,
        sameAs: same_as,
        image: image,
        name: name,
        description: description
      }.compact_blank
      encode_legacy_json(hash, escape_html: escape_html)
    end

    def legacy_org_json_ld(url:, image:, name:, description:, escape_html:)
      hash = {
        "@context": "http://schema.org",
        "@type": "Organization",
        mainEntityOfPage: {
          "@type": "WebPage",
          "@id": url
        },
        url: url,
        image: image,
        name: name,
        description: description
      }
      encode_legacy_json(hash, escape_html: escape_html)
    end

    def legacy_comment_hash(comment)
      created_iso = comment[:created_at].iso8601
      data = {
        "@type": "Comment",
        "@id": "#comment-#{comment[:id]}",
        text: comment[:text],
        author: {
          "@type": "Person",
          name: comment[:author_name],
          url: comment[:author_url]
        },
        datePublished: created_iso,
        dateModified: comment[:edited_at]&.iso8601 || created_iso,
        url: comment[:url],
        interactionStatistic: [
          {
            "@type": "InteractionCounter",
            interactionType: "https://schema.org/LikeAction",
            userInteractionCount: comment[:public_reactions_count]
          },
        ]
      }
      if comment[:ancestry].present?
        parent_id = comment[:ancestry].split("/").last.to_i
        data[:parentItem] = { "@type": "Comment", "@id": "#comment-#{parent_id}" }
      end
      data
    end

    def legacy_article_json_ld(article:, roots:, escape_html:)
      date_modified = article[:edited_at]&.iso8601 || article[:date_published]
      json_ld = {
        "@context": "http://schema.org",
        "@type": "Article",
        mainEntityOfPage: {
          "@type": "WebPage",
          "@id": article[:url]
        },
        url: article[:url],
        image: article[:images],
        publisher: {
          "@context": "http://schema.org",
          "@type": "Organization",
          name: article[:publisher_name],
          logo: {
            "@context": "http://schema.org",
            "@type": "ImageObject",
            url: article[:logo_url],
            width: "192",
            height: "192"
          }
        },
        headline: article[:headline],
        author: {
          "@context": "http://schema.org",
          "@type": "Person",
          url: article[:author_url],
          name: article[:author_name]
        },
        datePublished: article[:date_published],
        dateModified: date_modified
      }
      return encode_legacy_json(json_ld, escape_html: escape_html) unless article[:comments_count].positive?

      json_ld[:mainEntity] = {
        "@type": "DiscussionForumPosting",
        "@id": "#article-discussion-#{article[:id]}",
        headline: article[:headline],
        text: article[:processed_html_final],
        author: {
          "@type": "Person",
          name: article[:author_name],
          url: article[:author_url]
        },
        datePublished: article[:date_published],
        dateModified: date_modified,
        url: article[:url],
        interactionStatistic: [
          {
            "@type": "InteractionCounter",
            interactionType: "https://schema.org/CommentAction",
            userInteractionCount: article[:comments_count]
          },
          {
            "@type": "InteractionCounter",
            interactionType: "https://schema.org/LikeAction",
            userInteractionCount: article[:public_reactions_count]
          },
        ]
      }
      if roots.any?
        json_ld[:mainEntity][:comment] = roots.map do |root|
          entry = legacy_comment_hash(root)
          if root[:replies].any?
            entry[:comment] = root[:replies].map { |reply| legacy_comment_hash(reply) }
          end
          entry
        end
      end
      encode_legacy_json(json_ld, escape_html: escape_html)
    end

    def encode_legacy_json(hash, escape_html:)
      prev = ActiveSupport::JSON::Encoding.escape_html_entities_in_json
      ActiveSupport::JSON::Encoding.escape_html_entities_in_json = escape_html
      hash.to_json
    ensure
      ActiveSupport::JSON::Encoding.escape_html_entities_in_json = prev
    end

    it "matches legacy User JSON-LD byte-for-byte across 1,000 seeded random inputs" do
      rng = Random.new(424_242)
      1_000.times do
        args = {
          url: tricky_pool.sample(random: rng),
          twitter: tricky_pool.sample(random: rng),
          github: tricky_pool.sample(random: rng),
          website: tricky_pool.sample(random: rng),
          image: tricky_pool.sample(random: rng),
          name: tricky_pool.sample(random: rng),
          description: tricky_pool.sample(random: rng),
          escape_html: rng.rand < 0.8
        }
        native = described_class.serialize_user_json_ld(
          args[:url], args[:twitter], args[:github], args[:website],
          args[:image], args[:name], args[:description],
          escape_html_entities: args[:escape_html]
        )
        expect(native).to eq(legacy_user_json_ld(**args)), -> { "args: #{args.inspect}" }
      end
    end

    it "matches legacy Organization JSON-LD byte-for-byte across 1,000 seeded random inputs" do
      rng = Random.new(424_242)
      1_000.times do
        args = {
          url: tricky_pool.sample(random: rng),
          image: tricky_pool.sample(random: rng),
          name: tricky_pool.sample(random: rng),
          description: tricky_pool.sample(random: rng),
          escape_html: rng.rand < 0.8
        }
        native = described_class.serialize_organization_json_ld(
          args[:url], args[:image], args[:name], args[:description],
          escape_html_entities: args[:escape_html]
        )
        expect(native).to eq(legacy_org_json_ld(**args)), -> { "args: #{args.inspect}" }
      end
    end

    it "matches legacy Article + DiscussionForumPosting + Comment JSON-LD across 1,000 seeded random inputs" do
      rng = Random.new(424_242)
      base_epoch = 1_700_000_000
      1_000.times do
        escape_html = rng.rand < 0.85
        comments_count = rng.rand < 0.3 ? 0 : rng.rand(1..20)
        edited_at = rng.rand < 0.4 ? Time.at(base_epoch + rng.rand(0..10_000_000)).utc : nil
        article = {
          id: rng.rand(1..999_999),
          url: tricky_pool.sample(random: rng),
          images: Array.new(rng.rand(0..3)) { tricky_pool.sample(random: rng) },
          publisher_name: tricky_pool.compact.sample(random: rng) || "DEV",
          logo_url: tricky_pool.sample(random: rng),
          headline: tricky_pool.sample(random: rng),
          author_url: tricky_pool.sample(random: rng),
          author_name: tricky_pool.sample(random: rng),
          date_published: rng.rand < 0.9 ? Time.at(base_epoch + rng.rand(0..5_000_000)).utc.iso8601 : nil,
          edited_at: edited_at,
          comments_count: comments_count,
          processed_html_final: comments_count.positive? ? tricky_pool.sample(random: rng) : nil,
          public_reactions_count: rng.rand(0..5000)
        }

        roots = []
        root_flat = []
        reply_flat = []
        if comments_count.positive?
          root_count = rng.rand(0..4)
          root_count.times do |r_idx|
            root_id = ((r_idx + 1) * 100) + rng.rand(1..50)
            created_at = Time.at(base_epoch + rng.rand(0..10_000_000)).utc
            c_edited = rng.rand < 0.35 ? Time.at(created_at.tv_sec + rng.rand(60..100_000)).utc : nil
            reply_count = rng.rand(0..3)
            replies = Array.new(reply_count) do |c_idx|
              r_created = Time.at(created_at.tv_sec + ((c_idx + 1) * 120)).utc
              r_edited = rng.rand < 0.3 ? Time.at(r_created.tv_sec + 300).utc : nil
              ancestry = rng.rand < 0.5 ? root_id.to_s : "#{root_id - 1}/#{root_id}"
              {
                id: (root_id * 10) + c_idx + 1,
                text: tricky_pool.sample(random: rng),
                author_name: tricky_pool.sample(random: rng),
                author_url: tricky_pool.sample(random: rng),
                created_at: r_created,
                edited_at: r_edited,
                url: tricky_pool.sample(random: rng),
                public_reactions_count: rng.rand(0..500),
                ancestry: ancestry
              }
            end
            root = {
              id: root_id,
              text: tricky_pool.sample(random: rng),
              author_name: tricky_pool.sample(random: rng),
              author_url: tricky_pool.sample(random: rng),
              created_at: created_at,
              edited_at: c_edited,
              url: tricky_pool.sample(random: rng),
              public_reactions_count: rng.rand(0..500),
              ancestry: [nil, "", "  "].sample(random: rng),
              replies: replies
            }
            roots << root
            root_flat.push(
              root[:id], root[:text], root[:author_name], root[:author_url],
              root[:created_at].tv_sec, root[:edited_at]&.tv_sec, root[:url],
              root[:public_reactions_count], root[:ancestry], replies.size
            )
            replies.each do |reply|
              reply_flat.push(
                reply[:id], reply[:text], reply[:author_name], reply[:author_url],
                reply[:created_at].tv_sec, reply[:edited_at]&.tv_sec, reply[:url],
                reply[:public_reactions_count], reply[:ancestry]
              )
            end
          end
        end

        article_fields = [
          article[:id], article[:url], article[:images], article[:publisher_name],
          article[:logo_url], article[:headline], article[:author_url], article[:author_name],
          article[:date_published], article[:edited_at]&.tv_sec, article[:comments_count],
          article[:processed_html_final], article[:public_reactions_count]
        ]
        native = described_class.serialize_article_json_ld(
          article_fields,
          root_flat.empty? ? nil : root_flat,
          reply_flat.empty? ? nil : reply_flat,
          escape_html_entities: escape_html,
        )
        expected = legacy_article_json_ld(article: article, roots: roots, escape_html: escape_html)
        expect(native).to eq(expected), -> { "article=#{article.inspect} roots=#{roots.inspect}" }
      end
    end

    it "returns nil for out-of-domain inputs and wraps pre-encoded JSON cleanly", :aggregate_failures do
      expect(described_class.serialize_user_json_ld("https://dev.to/a", nil, nil, "\u00A0", nil, "A", nil)).to be_nil
      expect(described_class.serialize_article_json_ld([1, 2, 3])).to be_nil
      invalid_utf8 = (+"\xFF").force_encoding(Encoding::UTF_8)
      expect(described_class.serialize_organization_json_ld(invalid_utf8, nil, "Org", "Desc")).to be_nil

      bad_article = [1, "https://dev.to/a", [], "DEV", nil, "T", nil, nil, nil, nil, 1, "<p>x</p>", 0]
      bad_root = [10, "<p>c</p>", "A", "https://dev.to/a", 1_700_000_000, nil, "https://dev.to/c", 0, "bad-anc", 0]
      expect(described_class.serialize_article_json_ld(bad_article, bad_root, nil)).to be_nil

      valid_root = [10, "<p>c</p>", "A", "https://dev.to/a", 1_700_000_000, nil, "https://dev.to/c", 0, nil, 0]
      extra_reply = [11, "<p>r</p>", "B", "https://dev.to/b", 1_700_000_100, nil, "https://dev.to/r", 0, "10"]
      expect(described_class.serialize_article_json_ld(bad_article, nil, extra_reply)).to be_nil
      expect(described_class.serialize_article_json_ld(bad_article, valid_root, extra_reply)).to be_nil

      wrapped = ForemNative::PreEncodedJson.new('{"ok":true}')
      expect(wrapped.json).to eq('{"ok":true}')
      expect(wrapped.to_s).to eq('{"ok":true}')
    end
  end

  describe ".extract_enrichable_image_srcs and .enrich_html_image_attributes" do
    let(:liquid_tag_selectors) do
      [
        ".liquid-comment img",
        ".ltag-github-readme-tag img",
        ".ltag__link__pic img",
        ".ltag__link__servicename img",
        ".ltag__link__taglist img",
        ".ltag__reddit--container img",
        ".ltag__stackexchange--container img",
        ".ltag__twitter-tweet img",
        ".ltag__user img",
        ".ltag__user-subscription-tag img",
        ".ltag_github-liquid-tag img",
        ".podcastliquidtag img",
      ].join(", ")
    end

    let(:liquid_tag_classes) do
      %w[
        liquid-comment
        ltag-github-readme-tag
        ltag__link__pic
        ltag__link__servicename
        ltag__link__taglist
        ltag__reddit--container
        ltag__stackexchange--container
        ltag__twitter-tweet
        ltag__user
        ltag__user-subscription-tag
        ltag_github-liquid-tag
        podcastliquidtag
      ]
    end

    def legacy_extract_enrichable_image_srcs(html)
      return [] unless html&.match?(/<img/i)

      doc = Nokogiri::HTML.fragment(html)
      all_images = doc.css("img")
      images = all_images - doc.css(liquid_tag_selectors)
      images.map { |img| img.attr("src") }
    end

    def legacy_enrich_html_image_attributes(html, enrichments)
      return html unless html&.match?(/<img/i)

      doc = Nokogiri::HTML.fragment(html)
      all_images = doc.css("img")
      images = all_images - doc.css(liquid_tag_selectors)
      images.each_with_index do |img, idx|
        entry = enrichments[idx]
        next unless entry

        width, height, animated = entry
        img["width"] = width
        img["height"] = height
        img["data-animated"] = true if animated
      end
      images.any? ? doc.to_html : html
    end

    it "handles nil, empty, no-img, and all 12 liquid container classes cleanly", :aggregate_failures do
      expect(described_class.extract_enrichable_image_srcs(nil)).to eq([])
      expect(described_class.extract_enrichable_image_srcs("")).to eq([])
      expect(described_class.extract_enrichable_image_srcs("<p>Plain prose 🚀</p>")).to eq([])

      liquid_tag_classes.each do |cls|
        html = %(<div class="outer #{cls}"><a href="/x"><img src="https://example.com/a.png"></a></div>)
        expect(described_class.extract_enrichable_image_srcs(html)).to eq([])
        expect(described_class.enrich_html_image_attributes(html, [])).to equal(html)
      end

      # An `<img>` with a liquid class on itself (not an ancestor) is still enrichable.
      self_cls = '<p><img class="ltag__user" src="https://example.com/self.gif"></p>'
      expect(described_class.extract_enrichable_image_srcs(self_cls)).to eq(["https://example.com/self.gif"])
    end

    it "returns the original string object when no image is enriched and nil on out-of-domain inputs",
       :aggregate_failures do
      html = '<p><img src="https://example.com/a.png" alt="pic"></p>'
      expect(described_class.enrich_html_image_attributes(html, [nil])).to equal(html)

      already_enriched = '<p><img src="https://example.com/a.png" width="800" height="600"></p>' \
                         '<p><img src="https://example.com/b.gif" width="320" height="240" data-animated="true"></p>'
      expect(
        described_class.enrich_html_image_attributes(
          already_enriched,
          [[800, 600, false], [320, 240, true]],
        ),
      ).to equal(already_enriched)

      expect(described_class.extract_enrichable_image_srcs('<p><IMG src="https://example.com/a.png"></p>')).to be_nil
      expect(described_class.extract_enrichable_image_srcs('<p><img src="https://example.com/a.png">')).to be_nil
      expect(described_class.extract_enrichable_image_srcs("\uFEFF#{html}")).to be_nil
      expect(described_class.enrich_html_image_attributes(html, [])).to be_nil
      expect(described_class.enrich_html_image_attributes(html, [["10\"x", "20", false]])).to be_nil
      expect(described_class.enrich_html_image_attributes(html, [%w[10 20 yes]])).to be_nil
      expect(described_class.enrich_html_image_attributes(html, "not-an-array")).to be_nil
    end

    it "matches Nokogiri bit-for-bit across 1,000 randomized canonical HTML fragments" do
      require "nokogiri"

      rng = Random.new(424_242)
      urls = [
        "https://example.com/photo.jpg",
        "https://cdn.example.com/img.png?w=800&amp;fit=crop",
        "https://i.giphy.com/media/abc123/source.gif",
        "/uploads/articles/local_123.png",
        nil,
      ]
      extra_attrs = [
        "",
        ' alt="diagram 🚀"',
        ' width="10"',
        ' height="20"',
        ' width="10" height="20"',
        ' data-animated="false" height="5"',
        ' loading="lazy" alt="日本語"',
      ]

      1_000.times do |i|
        parts = Array.new(rng.rand(1..6)) do
          case rng.rand(6)
          when 0
            "<p>Hello #{rng.rand(100)} &amp; world 🚀</p>"
          when 1
            src = urls.sample(random: rng)
            attrs = extra_attrs.sample(random: rng)
            src_attr = src ? %( src="#{src}") : ""
            "<p><img#{src_attr}#{attrs}></p>"
          when 2
            cls = liquid_tag_classes.sample(random: rng)
            src = urls.compact.sample(random: rng)
            %(<div class="#{cls}"><p><img src="#{src}" alt="liquid"></p></div>)
          when 3
            cls = liquid_tag_classes.sample(random: rng)
            src1 = urls.compact.sample(random: rng)
            src2 = urls.compact.sample(random: rng)
            %(<div class="card #{cls}"><a href="https://example.com"><img src="#{src1}"></a></div>) +
              %(<p><img src="#{src2}"></p>)
          when 4
            "<pre><code>const x = 1;</code></pre>"
          else
            src = urls.compact.sample(random: rng)
            %(<p><a href="https://example.com/full"><img src="#{src}" loading="lazy"></a></p>)
          end
        end

        html = Nokogiri::HTML.fragment(parts.join("\n")).to_html

        actual_srcs = described_class.extract_enrichable_image_srcs(html)
        expected_srcs = legacy_extract_enrichable_image_srcs(html)
        expect(actual_srcs).to eq(expected_srcs), "extract iteration #{i}: html=#{html.inspect}"

        enrichments = actual_srcs.map do |src|
          next nil if src.nil? || rng.rand(4).zero?

          if rng.rand(10).zero?
            [nil, nil, rng.rand(2).zero?]
          else
            [rng.rand(10..2000), rng.rand(10..2000), rng.rand(3).zero?]
          end
        end

        actual_html = described_class.enrich_html_image_attributes(html, enrichments)
        expected_html = legacy_enrich_html_image_attributes(html, enrichments)
        expect(actual_html).to eq(expected_html),
                               "enrich iteration #{i}: html=#{html.inspect} enrichments=#{enrichments.inspect}"
      end
    end
  end

  describe ".serialize_reaction_notification_json and .build_reaction_notification_upsert_sql" do
    def legacy_reaction_notification_json(users, siblings, recent_updated_at, reactable)
      build_user = lambda do |u|
        {
          id: u[:id],
          class: { name: "User" },
          name: u[:name],
          username: u[:username],
          path: "/#{u[:username]}",
          profile_image_90: u[:profile_image_90],
          comments_count: u[:comments_count],
          created_at: u[:created_at]
        }
      end

      recent = siblings.first
      recent_user = users[recent[:user_idx]]
      payload = {
        user: build_user.call(recent_user),
        reaction: {
          category: recent[:category],
          reactable_type: reactable[:reactable_type],
          reactable_id: reactable[:id],
          reactable: {
            path: reactable[:path],
            title: reactable[:title],
            class: { name: reactable[:class_name] }
          },
          aggregated_siblings: siblings.map do |s|
            {
              category: s[:category],
              created_at: s[:created_at],
              user: build_user.call(users[s[:user_idx]])
            }
          end,
          updated_at: recent_updated_at
        }
      }
      ActiveSupport::JSON.encode(payload)
    end

    def pack_reaction_users(users)
      flat = []
      users.each do |u|
        sec = u[:created_at]&.tv_sec
        ms = u[:created_at] ? (u[:created_at].nsec / 1_000_000) : nil
        flat.push(u[:id], u[:name], u[:username], u[:profile_image_90], u[:comments_count], sec, ms)
      end
      flat
    end

    def pack_reaction_siblings(siblings)
      flat = []
      siblings.each do |s|
        sec = s[:created_at]&.tv_sec
        ms = s[:created_at] ? (s[:created_at].nsec / 1_000_000) : nil
        flat.push(s[:category], sec, ms, s[:user_idx])
      end
      flat
    end

    it "returns nil for out-of-domain inputs" do
      users_flat = [1, "Ada", "ada", "https://cdn.example/a.png", 2, 1_700_000_000, 0]
      siblings_flat = ["like", 1_700_000_100, 0, 0]
      reactable = [42, "Article", "/u/post", "Post", "Article"]

      expect(described_class.serialize_reaction_notification_json(
               users_flat, [], 1_700_000_100, 0, reactable
             )).to be_nil
      expect(described_class.serialize_reaction_notification_json(
               users_flat, ["like", 1, 0, 5], 1_700_000_100, 0, reactable
             )).to be_nil
      expect(described_class.build_reaction_notification_upsert_sql(
               "InvalidType", 1, nil, users_flat, siblings_flat, 1_700_000_100, 0, reactable, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_reaction_notification_upsert_sql(
               "User", 0, nil, users_flat, siblings_flat, 1_700_000_100, 0, reactable, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_reaction_notification_upsert_sql(
               "User", 1, -1, users_flat, siblings_flat, 1_700_000_100, 0, reactable, 1_700_000_200, 0
             )).to be_nil
      bad_reactable = [42, "Art\0icle", "/u/post", "Title", "Article"]
      expect(described_class.build_reaction_notification_upsert_sql(
               "User", 1, nil, users_flat, siblings_flat, 1_700_000_100, 0, bad_reactable, 1_700_000_200, 0
             )).to be_nil
    end

    it "matches ActiveSupport::JSON.encode and builds valid SQL across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      categories = %w[like unicorn exploding_head raised_hands fire]
      names = ["Ada Lovelace", "O'Connor <Admin>", "José & Maria 🚀", "Quote \"Name\"\u2028Line", nil, ""]
      usernames = %w[ada oconnor jose_dev dev_user]
      titles = ["Hello <world> & 'friends'", "Comment title 🚀 \"quoted\"", "Plain post", nil]
      types = %w[Article Comment]

      1_000.times do |i|
        user_count = rng.rand(1..6)
        users = Array.new(user_count) do |idx|
          {
            id: idx + 1,
            name: names.sample(random: rng),
            username: usernames.sample(random: rng),
            profile_image_90: rng.rand(4).zero? ? nil : "https://cdn.example.com/u/#{idx}.png?w=90&h=90",
            comments_count: rng.rand(0..500),
            created_at: if rng.rand(5).zero?
                          nil
                        else
                          Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
                        end
          }
        end

        sibling_count = rng.rand(1..12)
        siblings = Array.new(sibling_count) do
          {
            category: categories.sample(random: rng),
            created_at: Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc,
            user_idx: rng.rand(0...user_count)
          }
        end

        recent_updated = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
        rtype = types.sample(random: rng)
        reactable = {
          id: rng.rand(1..100_000),
          reactable_type: rtype,
          path: "/user/item-#{i}",
          title: titles.sample(random: rng),
          class_name: rtype
        }

        users_flat = pack_reaction_users(users)
        siblings_flat = pack_reaction_siblings(siblings)
        reactable_fields = [
          reactable[:id], reactable[:reactable_type], reactable[:path], reactable[:title], reactable[:class_name]
        ]

        actual_json = described_class.serialize_reaction_notification_json(
          users_flat, siblings_flat, recent_updated.tv_sec, recent_updated.nsec / 1_000_000, reactable_fields
        )
        expected_json = legacy_reaction_notification_json(users, siblings, recent_updated, reactable)
        expect(actual_json).to eq(expected_json), "reaction json mismatch on iteration #{i}"

        receiver_type = rng.rand(2).zero? ? "User" : "Organization"
        receiver_col = receiver_type == "User" ? "user_id" : "organization_id"
        subforem_id = rng.rand(3).zero? ? nil : rng.rand(0..5)
        now_sec = rng.rand(1_700_000_000..1_800_000_000)
        now_usec = rng.rand(0..999_999)

        sql = described_class.build_reaction_notification_upsert_sql(
          receiver_type, rng.rand(1..50_000), subforem_id,
          users_flat, siblings_flat,
          recent_updated.tv_sec, recent_updated.nsec / 1_000_000,
          reactable_fields, now_sec, now_usec
        )
        expect(sql).to start_with(%{INSERT INTO "notifications" ("#{receiver_col}",})
        conflict_target = %{ON CONFLICT ("#{receiver_col}","notifiable_id","notifiable_type","action")}
        expect(sql).to include("#{conflict_target} WHERE (action IS NOT NULL) DO UPDATE SET")
        expect(sql).to include("CASE WHEN #{sibling_count} > CASE WHEN jsonb_typeof(")
        expect(sql).to include(expected_json.gsub("'", "''"))
        expect(sql).to end_with(' RETURNING "id"')
      end
    end
  end

  describe ".serialize_comment_notification_json and .build_comment_notification_bulk_upsert_sql" do
    def legacy_comment_notification_json(user, comment, ancestors)
      payload = {
        user: {
          id: user[:id],
          class: { name: "User" },
          name: user[:name],
          username: user[:username],
          path: user[:path],
          profile_image_90: user[:profile_image_90],
          comments_count: user[:comments_count],
          created_at: user[:created_at]
        },
        comment: {
          id: comment[:id],
          class: { name: "Comment" },
          path: comment[:path],
          processed_html: comment[:processed_html],
          created_at: comment[:created_at],
          updated_at: comment[:updated_at],
          ancestry: comment[:ancestry],
          depth: comment[:depth],
          ancestors: ancestors.map do |anc|
            {
              id: anc[:id],
              title: anc[:title],
              path: anc[:path],
              ancestry: anc[:ancestry],
              depth: anc[:depth],
              user: {
                username: anc[:user_username],
                name: anc[:user_name]
              }
            }
          end,
          commentable: {
            id: comment[:commentable_id],
            title: comment[:commentable_title],
            path: comment[:commentable_path],
            class: { name: comment[:commentable_class_name] }
          }
        }
      }
      ActiveSupport::JSON.encode(payload)
    end

    it "returns nil for out-of-domain inputs" do
      user_fields = [1, "Bob", "bob", "/bob", "https://cdn.example/b.png", 1, 1_700_000_000, 0]
      comment_fields = [
        10, "/bob/comment/a", "<p>Hi</p>", 1_700_000_100, 0, 1_700_000_100, 0,
        nil, 0, 5, "Post", "/a/post", "Article"
      ]

      expect(described_class.serialize_comment_notification_json([1], comment_fields, [])).to be_nil
      expect(described_class.serialize_comment_notification_json(user_fields, comment_fields, [1, 2])).to be_nil
      expect(described_class.build_comment_notification_bulk_upsert_sql(
               [], "Comment", 1, user_fields, comment_fields, [], 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_comment_notification_bulk_upsert_sql(
               [1, 0], "Comment", 1, user_fields, comment_fields, [], 1_700_000_200, 0
             )).to be_nil
    end

    it "matches ActiveSupport::JSON.encode and builds valid SQL across 1,000 randomized inputs" do
      rng = Random.new(424_242)
      html_samples = [
        "<p>Hello & welcome!</p>",
        "<p>It's a <code><script>alert('x')</script></code> test 🚀</p>",
        "<p>Line\u2028break\u2029here &amp; \"quotes\"</p>",
        "",
        nil,
      ]
      titles = ["Parent <title> & 'quote'", "Simple Title", "Emoji 🎉", nil]

      1_000.times do |i|
        u_created = if rng.rand(5).zero?
                      nil
                    else
                      Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
                    end
        c_created = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
        c_updated = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc

        user = {
          id: rng.rand(1..50_000),
          name: "User #{i} <O'Neil>",
          username: "user_#{i}",
          path: "/user_#{i}",
          profile_image_90: "https://cdn.example.com/#{i}.png",
          comments_count: rng.rand(0..200),
          created_at: u_created
        }

        depth = rng.rand(0..3)
        ancestors = Array.new(depth) do |d|
          {
            id: 100 + d,
            title: titles.sample(random: rng),
            path: "/anc_#{d}/comment/#{d}",
            ancestry: d.zero? ? nil : (100...(100 + d)).to_a.join("/"),
            depth: d,
            user_username: "anc_#{d}",
            user_name: "Ancestor <#{d}>"
          }
        end

        comment = {
          id: 1_000 + i,
          path: "/user_#{i}/comment/x#{i}",
          processed_html: html_samples.sample(random: rng),
          created_at: c_created,
          updated_at: c_updated,
          ancestry: depth.zero? ? nil : (100...(100 + depth)).to_a.join("/"),
          depth: depth,
          commentable_id: rng.rand(1..10_000),
          commentable_title: titles.sample(random: rng),
          commentable_path: "/author/article-#{i}",
          commentable_class_name: "Article"
        }

        user_fields = [
          user[:id], user[:name], user[:username], user[:path],
          user[:profile_image_90], user[:comments_count],
          u_created&.tv_sec, u_created ? (u_created.nsec / 1_000_000) : nil
        ]
        comment_fields = [
          comment[:id], comment[:path], comment[:processed_html],
          c_created.tv_sec, c_created.nsec / 1_000_000,
          c_updated.tv_sec, c_updated.nsec / 1_000_000,
          comment[:ancestry], comment[:depth],
          comment[:commentable_id], comment[:commentable_title],
          comment[:commentable_path], comment[:commentable_class_name]
        ]
        ancestors_flat = []
        ancestors.each do |a|
          ancestors_flat.push(a[:id], a[:title], a[:path], a[:ancestry], a[:depth], a[:user_username], a[:user_name])
        end

        actual_json = described_class.serialize_comment_notification_json(user_fields, comment_fields, ancestors_flat)
        expected_json = legacy_comment_notification_json(user, comment, ancestors)
        expect(actual_json).to eq(expected_json), "comment json mismatch on iteration #{i}"

        recipient_ids = Array.new(rng.rand(1..5)) { rng.rand(1..10) }
        sql = described_class.build_comment_notification_bulk_upsert_sql(
          recipient_ids, "Comment", rng.rand(3).zero? ? nil : rng.rand(0..5),
          user_fields, comment_fields, ancestors_flat,
          rng.rand(1_700_000_000..1_800_000_000), rng.rand(0..999_999),
          returning_id: rng.rand(2).zero?
        )
        expect(sql).to include("FROM unnest(ARRAY[#{recipient_ids.uniq.join(',')}]::bigint[]) AS u_id")
        expect(sql).to include('ON CONFLICT ("user_id","notifiable_id","notifiable_type") ' \
                               'WHERE (action IS NULL) DO NOTHING')
        expect(sql).not_to include("DO UPDATE")
        expect(sql).to include(expected_json.gsub("'", "''"))
      end
    end
  end

  describe ".serialize_follower_notification_json and .build_follower_notification_upsert_sql" do
    def legacy_follower_user_hash(user)
      {
        id: user[:id],
        class: { name: "User" },
        name: user[:name],
        username: user[:username],
        path: "/#{user[:username]}",
        profile_image_90: user[:profile_image_90],
        comments_count: user[:comments_count],
        created_at: user[:created_at]
      }
    end

    def legacy_follower_notification_json(primary_user, sibling_users)
      ActiveSupport::JSON.encode(
        {
          user: legacy_follower_user_hash(primary_user),
          aggregated_siblings: sibling_users.map { |u| legacy_follower_user_hash(u) }
        },
      )
    end

    it "returns nil for out-of-domain inputs" do
      user_fields = [1, "Ada", "ada", "https://cdn.example.com/1.png", 5, 1_700_000_000, 0]
      expect(described_class.serialize_follower_notification_json([], 0, 0)).to be_nil
      expect(described_class.serialize_follower_notification_json(user_fields, 0, 0)).to be_nil
      expect(described_class.serialize_follower_notification_json(user_fields, 1, 1)).to be_nil
      expect(described_class.serialize_follower_notification_json(user_fields, 0, 2)).to be_nil
      expect(described_class.build_follower_notification_upsert_sql(
               "Tag", 10, 20, false, user_fields, 0, 1, 1_700_000_100, 0
             )).to be_nil
      expect(described_class.build_follower_notification_upsert_sql(
               "User", 0, 20, false, user_fields, 0, 1, 1_700_000_100, 0
             )).to be_nil
      expect(described_class.build_follower_notification_upsert_sql(
               "User", 10, 0, false, user_fields, 0, 1, 1_700_000_100, 0
             )).to be_nil
    end

    it "matches ActiveSupport::JSON.encode and builds valid CTE upsert SQL across 1,000 randomized inputs" do
      rng = Random.new(424_246)
      names = ["Alice <Dev>", "Bob O'Reilly", "José 🚀", "Line\u2028Break", nil]

      1_000.times do |i|
        sibling_count = rng.rand(1..5)
        external_primary = rng.rand(4).zero?
        total_users = external_primary ? sibling_count + 1 : sibling_count

        users = Array.new(total_users) do |idx|
          created_at = if rng.rand(5).zero?
                         nil
                       else
                         Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
                       end
          {
            id: 100 + (i * 10) + idx,
            name: names.sample(random: rng),
            username: "follower_#{i}_#{idx}",
            profile_image_90: "https://cdn.example.com/u/#{idx}.png",
            comments_count: rng.rand(0..500),
            created_at: created_at
          }
        end

        primary_idx = external_primary ? sibling_count : rng.rand(0...sibling_count)
        users_flat = []
        users.each do |u|
          ts = u[:created_at]
          users_flat.push(
            u[:id], u[:name], u[:username], u[:profile_image_90],
            u[:comments_count], ts&.tv_sec, ts ? (ts.nsec / 1_000_000) : nil
          )
        end

        actual_json = described_class.serialize_follower_notification_json(users_flat, primary_idx, sibling_count)
        expected_json = legacy_follower_notification_json(users[primary_idx], users[0...sibling_count])
        expect(actual_json).to eq(expected_json), "follower json mismatch on iteration #{i}"

        receiver_type = rng.rand(2).zero? ? "User" : "Organization"
        receiver_col = receiver_type == "User" ? "user_id" : "organization_id"
        receiver_id = rng.rand(1..10_000)
        notifiable_id = rng.rand(1..100_000)
        is_read = rng.rand(2).zero?

        sql = described_class.build_follower_notification_upsert_sql(
          receiver_type, receiver_id, notifiable_id, is_read,
          users_flat, primary_idx, sibling_count,
          rng.rand(1_700_000_000..1_800_000_000), rng.rand(0..999_999)
        )
        expect(sql).to include("WHERE \"#{receiver_col}\" = #{receiver_id} AND \"action\" = 'Follow'")
        expect(sql).to include("\"read\" = #{is_read ? 'TRUE' : 'FALSE'}")
        expect(sql).to include(expected_json.gsub("'", "''"))
      end
    end
  end

  describe ".build_article_mention_notification_insert_sql and .build_comment_mention_notification_insert_sql" do
    it "returns nil for out-of-domain inputs" do
      user_fields = [1, "Ada", "ada", "/ada", "https://cdn.example.com/1.png", 5, 1_700_000_000, 0]
      article_fields = [10, "ruby, rust", "Title", "/ada/title", 1_700_000_100, 0, 1_700_000_050, 0, "Nov 14", 3]
      comment_fields = [
        20, "/ada/c/1", "<p>hi</p>", 1_700_000_100, 0, 1_700_000_100, 0, nil, 0, 10, "Post", "/p", "Article"
      ]

      expect(described_class.build_article_mention_notification_insert_sql(
               0, 99, 1, user_fields, article_fields, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_article_mention_notification_insert_sql(
               7, 0, 1, user_fields, article_fields, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_comment_mention_notification_insert_sql(
               0, 99, 1, user_fields, comment_fields, [], 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_comment_mention_notification_insert_sql(
               7, 0, 1, user_fields, comment_fields, [], 1_700_000_200, 0
             )).to be_nil
    end

    it "matches ActiveSupport::JSON.encode and builds valid mention SQL across 1,000 randomized inputs" do
      rng = Random.new(424_247)
      titles = ["It's <fast> & \"clean\"", "Emoji 🚀", "Plain", nil]
      tag_lists = ["ruby, rust", "", nil, "a, b, "]

      1_000.times do |i|
        u_ts = Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
        t1 = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
        t2 = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc

        user_hash = {
          id: rng.rand(1..10_000),
          class: { name: "User" },
          name: "User <#{i}> 'O'",
          username: "u#{i}",
          path: "/u#{i}",
          profile_image_90: "https://cdn.example.com/#{i}.png",
          comments_count: rng.rand(0..50),
          created_at: u_ts
        }
        user_fields = [
          user_hash[:id], user_hash[:name], user_hash[:username], user_hash[:path],
          user_hash[:profile_image_90], user_hash[:comments_count], u_ts.tv_sec, u_ts.nsec / 1_000_000
        ]

        uid = rng.rand(1..50_000)
        mid = rng.rand(1..50_000)
        subforem_id = rng.rand(3).zero? ? nil : rng.rand(0..5)

        if i.even?
          raw_tags = tag_lists.sample(random: rng)
          title = titles.sample(random: rng)
          article_hash = {
            id: 500 + i,
            cached_tag_list_array: (raw_tags || "").split(", "),
            class: { name: "Article" },
            title: title,
            path: "/u#{i}/post-#{i}",
            updated_at: t1,
            published_at: t2,
            readable_publish_date: "Nov 14",
            reading_time: rng.rand(1..15)
          }
          article_fields = [
            article_hash[:id], raw_tags, title, article_hash[:path],
            t1.tv_sec, t1.nsec / 1_000_000, t2.tv_sec, t2.nsec / 1_000_000,
            article_hash[:readable_publish_date], article_hash[:reading_time]
          ]
          expected_json = ActiveSupport::JSON.encode({ user: user_hash, article: article_hash })
          sql = described_class.build_article_mention_notification_insert_sql(
            uid, mid, subforem_id, user_fields, article_fields,
            rng.rand(1_700_000_000..1_800_000_000), rng.rand(0..999_999)
          )
        else
          comment_hash = {
            id: 900 + i,
            class: { name: "Comment" },
            path: "/u#{i}/comment/c#{i}",
            processed_html: "<p>@mention #{titles.sample(random: rng)}</p>",
            created_at: t1,
            updated_at: t2,
            ancestry: nil,
            depth: 0,
            ancestors: [],
            commentable: {
              id: 500 + i,
              title: titles.sample(random: rng),
              path: "/u#{i}/post-#{i}",
              class: { name: "Article" }
            }
          }
          comment_fields = [
            comment_hash[:id], comment_hash[:path], comment_hash[:processed_html],
            t1.tv_sec, t1.nsec / 1_000_000, t2.tv_sec, t2.nsec / 1_000_000,
            nil, 0, comment_hash[:commentable][:id], comment_hash[:commentable][:title],
            comment_hash[:commentable][:path], "Article"
          ]
          expected_json = ActiveSupport::JSON.encode({ user: user_hash, comment: comment_hash })
          sql = described_class.build_comment_mention_notification_insert_sql(
            uid, mid, subforem_id, user_fields, comment_fields, [],
            rng.rand(1_700_000_000..1_800_000_000), rng.rand(0..999_999)
          )
        end
        expect(sql).to include("FROM unnest(ARRAY[#{uid}]::bigint[]) AS u_id")
        expect(sql).to include("#{mid}, 'Mention', #{subforem_id.nil? ? 'NULL' : subforem_id}, NULL,")
        expect(sql).to include(expected_json.gsub("'", "''"))
        expect(sql).to end_with('DO NOTHING RETURNING "id"')
      end
    end
  end

  describe ".serialize_milestone_notification_json and .build_milestone_notification_insert_sql" do
    it "returns nil for out-of-domain inputs" do
      article_fields = [10, "ruby", "Title", "/ada/title", 1_700_000_100, 0, 1_700_000_050, 0, "Nov 14", 3]
      expect(described_class.serialize_milestone_notification_json([], "gif1")).to be_nil
      expect(described_class.build_milestone_notification_insert_sql(
               0, nil, "Milestone::View::1024", article_fields, "gif1", nil, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_milestone_notification_insert_sql(
               1, 99, "Milestone::View::1024", article_fields, "gif1", nil, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_milestone_notification_insert_sql(
               1, nil, "   ", article_fields, "gif1", nil, 1_700_000_200, 0
             )).to be_nil
    end

    it "matches ActiveSupport::JSON.encode and collapses user+org inserts across 1,000 randomized inputs" do
      rng = Random.new(424_248)
      gifs = %w[k2Da0UzLj9aQP 3oEjI6SIIHBdRxXI40 l0MYt5jPR6QX5pnqM]
      tag_lists = ["ruby, rust, performance", "news", "", nil]

      1_000.times do |i|
        t1 = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
        t2 = Time.at(rng.rand(1_600_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
        raw_tags = tag_lists.sample(random: rng)
        title = "Milestone <#{i}> & 'Quotes' 🎉"

        article_hash = {
          id: 1_000 + i,
          cached_tag_list_array: (raw_tags || "").split(", "),
          class: { name: "Article" },
          title: title,
          path: "/ada/m-#{i}",
          updated_at: t1,
          published_at: t2,
          readable_publish_date: "Dec 1",
          reading_time: rng.rand(1..20)
        }
        article_fields = [
          article_hash[:id], raw_tags, title, article_hash[:path],
          t1.tv_sec, t1.nsec / 1_000_000, t2.tv_sec, t2.nsec / 1_000_000,
          article_hash[:readable_publish_date], article_hash[:reading_time]
        ]
        user_gif = gifs.sample(random: rng)
        expected_user_json = ActiveSupport::JSON.encode({ article: article_hash, gif_id: user_gif })
        actual_json = described_class.serialize_milestone_notification_json(article_fields, user_gif)
        expect(actual_json).to eq(expected_user_json), "milestone json mismatch on iteration #{i}"

        org_id = rng.rand(2).zero? ? rng.rand(1..5_000) : nil
        org_gif = org_id ? gifs.sample(random: rng) : nil
        action = rng.rand(2).zero? ? "Milestone::View::2048" : "Milestone::Reaction::64"
        sql = described_class.build_milestone_notification_insert_sql(
          42, org_id, action, article_fields, user_gif, org_gif,
          rng.rand(1_700_000_000..1_800_000_000), rng.rand(0..999_999)
        )
        expect(sql).to include("(42,NULL,#{article_hash[:id]},'Article','#{action}',")
        expect(sql).to include(expected_user_json.gsub("'", "''"))
        if org_id
          expected_org_json = ActiveSupport::JSON.encode({ article: article_hash, gif_id: org_gif })
          expect(sql).to include(",(NULL,#{org_id},#{article_hash[:id]},'Article','#{action}',")
          expect(sql).to include(expected_org_json.gsub("'", "''"))
        else
          expect(sql).not_to include(",(NULL,")
        end
        expect(sql).to end_with(' ON CONFLICT DO NOTHING RETURNING "id"')
      end
    end
  end

  describe ".serialize_badge_achievement_notification_json and .build_badge_achievement_notification_insert_sql" do
    it "returns nil for out-of-domain inputs" do
      user_fields = [1, "Ada", "ada", "/ada", "https://cdn.example.com/1.png", 5, 1_700_000_000, 0]
      badge_fields = [7, "Context", "Title", "Desc", "https://cdn.example.com/b.png", 5]
      expect(described_class.serialize_badge_achievement_notification_json([], badge_fields)).to be_nil
      expect(described_class.serialize_badge_achievement_notification_json(user_fields, [])).to be_nil
      expect(described_class.build_badge_achievement_notification_insert_sql(
               0, 10, user_fields, badge_fields, 1_700_000_200, 0
             )).to be_nil
      expect(described_class.build_badge_achievement_notification_insert_sql(
               1, 0, user_fields, badge_fields, 1_700_000_200, 0
             )).to be_nil
    end

    it "matches ActiveSupport::JSON.encode and builds valid SQL across 1,000 randomized inputs" do
      rng = Random.new(424_249)
      messages = ["Great <work> & 'cheers'!", "Emoji 🏆", "", nil]

      1_000.times do |i|
        u_ts = if rng.rand(5).zero?
                 nil
               else
                 Time.at(rng.rand(1_500_000_000..1_800_000_000), rng.rand(0..999), :millisecond).utc
               end
        user_hash = {
          id: rng.rand(1..10_000),
          class: { name: "User" },
          name: "Winner <#{i}>",
          username: "winner_#{i}",
          path: "/winner_#{i}",
          profile_image_90: "https://cdn.example.com/w/#{i}.png",
          comments_count: rng.rand(0..100),
          created_at: u_ts
        }
        user_fields = [
          user_hash[:id], user_hash[:name], user_hash[:username], user_hash[:path],
          user_hash[:profile_image_90], user_hash[:comments_count],
          u_ts&.tv_sec, u_ts ? (u_ts.nsec / 1_000_000) : nil
        ]

        badge_id = rng.rand(1..500)
        ctx = messages.sample(random: rng)
        title = "Badge ##{i} <Special>"
        desc = rng.rand(2).zero? ? "Earned for 'consistency' & <effort>" : nil
        img = "https://cdn.example.com/badges/#{badge_id}.png"
        credits = rng.rand(0..50)
        badge_fields = [badge_id, ctx, title, desc, img, credits]

        expected_json = ActiveSupport::JSON.encode(
          {
            user: user_hash,
            badge_achievement: {
              badge_id: badge_id,
              rewarding_context_message: ctx,
              badge: {
                title: title,
                description: desc,
                badge_image_url: img,
                credits_awarded: credits
              }
            }
          },
        )
        actual_json = described_class.serialize_badge_achievement_notification_json(user_fields, badge_fields)
        expect(actual_json).to eq(expected_json), "badge achievement json mismatch on iteration #{i}"

        sql = described_class.build_badge_achievement_notification_insert_sql(
          user_hash[:id], 2_000 + i, user_fields, badge_fields,
          rng.rand(1_700_000_000..1_800_000_000), rng.rand(0..999_999)
        )
        expect(sql).to include("VALUES (#{user_hash[:id]},#{2_000 + i},'BadgeAchievement',NULL,")
        expect(sql).to include(expected_json.gsub("'", "''"))
        expect(sql).to include('ON CONFLICT ("user_id","notifiable_id","notifiable_type") ' \
                               'WHERE (action IS NULL) DO NOTHING RETURNING ')
      end
    end
  end

  describe "spam, phishing, obfuscation, and link-domain kernels" do
    let(:zero_width_regexp) { /[\u200B-\u200D\uFEFF\u00AD\u034F\u2060]/ }
    let(:obfuscated_regexp) { /[\u{1D400}-\u{1D7FF}\uFF10-\uFF19\uFF21-\uFF3A\uFF41-\uFF5A\u24B6-\u24E9]/ }
    let(:mixed_script_regexp) { /[A-Za-z][\p{Cyrillic}\p{Greek}]|[\p{Cyrillic}\p{Greek}][A-Za-z]/ }
    let(:confusable_chars) do
      {
        "А" => "A", "В" => "B", "Е" => "E", "Ѕ" => "S", "І" => "I", "Ј" => "J",
        "К" => "K", "М" => "M", "Н" => "H", "О" => "O", "Р" => "P", "С" => "C",
        "Т" => "T", "У" => "Y", "Х" => "X", "а" => "a", "в" => "b", "е" => "e",
        "ѕ" => "s", "і" => "i", "ј" => "j", "к" => "k", "м" => "m", "н" => "h",
        "о" => "o", "р" => "p", "с" => "c", "т" => "t", "у" => "y", "х" => "x",
        "Α" => "A", "Β" => "B", "Ε" => "E", "Ζ" => "Z", "Η" => "H", "Ι" => "I",
        "Κ" => "K", "Μ" => "M", "Ν" => "N", "Ο" => "O", "Ρ" => "P", "Τ" => "T",
        "Υ" => "Y", "Χ" => "X", "α" => "a", "ο" => "o", "ρ" => "p", "υ" => "u"
      }
    end
    let(:confusable_regexp) { Regexp.union(confusable_chars.keys) }
    let(:platform_impersonation_pattern) do
      /\b(?:
        (?:dev(?:\.to)?|forem)\s+(?:
          support|team|staff|admin(?:istrator)?s?|security|mod(?:erator)?s?|official|help\s*desk|verif\w*|bot
        ) |
        official\s+(?:account|support|team|staff|bot|notice|verification)\b.*?\b(?:dev|forem|platform|community) |
        (?:support|security|verification)\s+(?:team|bot|staff|desk)\b
      )/ix
    end
    let(:phishing_or_signup_pattern) do
      /\b(?:
        mandatory\s+(?:user\s+|account\s+)?verif\w* |
        require\s+verif\w*\s+of\s+your\s+account |
        verif\w*\s+(?:your\s+account|deadline|required|immediately) |
        failure\s+to\s+verif\w* |
        restricted\s+access |
        log\s*in\s+via\s+(?:the\s+)?link |
        confirm\s+your\s+(?:account|identity|credentials) |
        sign\s*up\s+(?:
          now|here|today|via|at|below|link|for\s+free|to\s+(?:claim|get|receive|unlock|verify|continue|access)
        ) |
        register\s+(?:now|here|today|via|at|below|your\s+account|to\s+(?:claim|get|receive|unlock|verify)) |
        create\s+(?:an?\s+)?(?:free\s+)?account\s+(?:now|here|today|via|at|below)
      )/ix
    end
    let(:shortener_link_pattern) do
      %r{
        \b(?:https?://)?
        (?:tr\.ee|bit\.ly|tinyurl\.com|t\.co|rb\.gy|is\.gd|cutt\.ly|rebrand\.ly|shorturl\.at)/[A-Za-z0-9_-]+
      }ix
    end
    let(:linked_signup_cue_pattern) do
      /\b(?:
        sign\s*up|signup|register|log\s*in|verif\w*|official|support|claim\s+your|free\s+account
      )\b/ix
    end
    let(:profile_spam_trigger_terms) do
      [
        "buy links", "buying links", "backlinks", "link building", "seo services",
        "casino", "gambling", "betting", "escort", "prostitut",
        "porn", "onlyfans", "crypto pump", "forex signals", "loan shark"
      ]
    end

    it "matches Settings::RateLimit.trigger_spam_for? across edge cases and 1,000 randomized inputs" do
      expect(described_class.spam_text_matches_any_term_ci(nil, ["spam"])).to be(false)
      expect(described_class.spam_text_matches_any_term_ci("hello", [])).to be(false)
      expect(described_class.spam_text_matches_any_term_ci("hello", [""])).to be(true)
      expect(described_class.spam_text_matches_any_term_ci("café", ["café"])).to be_nil
      expect(described_class.spam_text_matches_any_term_ci("\u212Aey", ["key"])).to be_nil

      rng = Random.new(424_242)
      words = %w[ruby rust forem casino backlink dev.to hello world 🚀 — “quote” foo.bar [special]+ $100]
      1_000.times do |i|
        text = Array.new(rng.rand(0..12)) { words.sample(random: rng) }.join(" ")
        terms = Array.new(rng.rand(0..6)) do
          t = words.select(&:ascii_only?).sample(random: rng)
          rng.rand(2).zero? ? t.upcase : t.downcase
        end
        expected = if terms.empty?
                     false
                   else
                     Regexp.new("(#{terms.map { |t| Regexp.escape(t) }.join('|')})", true).match?(text)
                   end
        actual = described_class.spam_text_matches_any_term_ci(text, terms)
        expect(actual).to eq(expected),
                          "trigger_spam_for mismatch on iter #{i}: text=#{text.inspect} terms=#{terms.inspect}"
      end
    end

    it "matches Ai::PhishingSignupCheck.unicode_obfuscated? across edge cases and 1,000 randomized inputs" do
      expect(described_class.spam_unicode_obfuscated(nil)).to be(false)
      expect(described_class.spam_unicode_obfuscated("")).to be(false)
      expect(described_class.spam_unicode_obfuscated("𝘿𝙚𝙫 𝙎𝙪𝙥𝙥𝙤𝙧𝙩 𝙏𝙚𝙖𝙢")).to be(true)
      expect(described_class.spam_unicode_obfuscated("Dеar User")).to be(true)
      expect(described_class.spam_unicode_obfuscated("Docker-контейнер")).to be(false)
      expect(described_class.spam_unicode_obfuscated("こんにちは，世界")).to be(false)

      rng = Random.new(424_243)
      tokens = [
        "Dev", "Team", "123", "-", " ", "контейнер", "е", "о", "α", "Ω",
        "𝙈", "Ａ", "①", "Ⓐ", "🚀", "日本語", "café", "\u200B"
      ]
      1_000.times do |i|
        text = Array.new(rng.rand(0..10)) { tokens.sample(random: rng) }.join
        expected = text.match?(obfuscated_regexp) || text.match?(mixed_script_regexp)
        expect(described_class.spam_unicode_obfuscated(text)).to eq(expected),
                                                                 "obfuscated mismatch on iter #{i}: #{text.inspect}"
      end
    end

    it "matches Ai::PhishingSignupCheck.normalize_obfuscated_text across edge cases and 1,000 randomized inputs" do
      ascii = "Normal Developer Text"
      expect(described_class.spam_normalize_obfuscated_text(ascii)).to equal(ascii)
      expect(described_class.spam_normalize_obfuscated_text("   \t\n ")).to eq("")
      expect(described_class.spam_normalize_obfuscated_text(nil)).to eq("")
      expect(described_class.spam_normalize_obfuscated_text("Dеar User, Suрроrt Воt")).to eq("Dear User, Support Bot")
      expect(described_class.spam_normalize_obfuscated_text("Hel\u200Blo\uFEFF!")).to eq("Hello!")
      # NFKC-decomposable math italic defers to Ruby
      expect(described_class.spam_normalize_obfuscated_text("𝙈𝙖𝙣𝙙𝙖𝙩𝙤𝙧𝙮")).to be_nil

      rng = Random.new(424_244)
      safe_tokens = [
        "Hello", " ", "\t", "Dev", "Support", "!", "\u200B", "\uFEFF", "\u00AD",
        "е", "о", "р", "А", "В", "α", "ο", "🚀", "—", "“hi”", "ж"
      ]
      1_000.times do |i|
        text = Array.new(rng.rand(0..12)) { safe_tokens.sample(random: rng) }.join
        expected = if text.strip.empty?
                     ""
                   else
                     text.gsub(zero_width_regexp, "").unicode_normalize(:nfkc).gsub(confusable_regexp, confusable_chars)
                   end
        actual = described_class.spam_normalize_obfuscated_text(text)
        expect(actual).to eq(expected), "normalize mismatch on iter #{i}: #{text.inspect}"
      end
    end

    it "matches Spam::Handler HTML link domain extractors across edge cases and 1,000 randomized inputs" do
      edge_first = [
        described_class.spam_extract_first_html_link_domain(nil),
        described_class.spam_extract_first_html_link_domain("<p>no links</p>"),
        described_class.spam_extract_first_html_link_domain('<a href="https://Example.COM/x">x</a>'),
        described_class.spam_extract_first_html_link_domain('<a href="/relative">x</a>'),
        described_class.spam_extract_first_html_link_domain('<a href="mailto:user@example.com">x</a>'),
      ]
      expect(edge_first).to eq([false, false, "Example.COM", false, nil])

      edge_all = [
        described_class.spam_extract_html_link_domains(nil, 25),
        described_class.spam_extract_html_link_domains('<A href="https://a.com">x</A>', 25),
        described_class.spam_extract_html_link_domains('<a href="https://a.com">x</a>', 0),
        described_class.spam_extract_html_link_domains('<a href="mailto:user@example.com">x</a>', 25),
      ]
      expect(edge_all).to eq([[], [], [], nil])

      rng = Random.new(424_245)
      hrefs = [
        "https://Example.COM/post?a=1&b=2%203",
        "http://sub.dev.to:8080/path#sec",
        "https://github.com/forem/forem",
        "https://blog.rust-lang.org/2026/01/01/news.html",
        "/local/article",
        "#heading-1",
        "",
      ]
      1_000.times do |i|
        parts = Array.new(rng.rand(0..8)) do
          href = hrefs.sample(random: rng)
          case rng.rand(4)
          when 0 then %(<a href="#{href}">link</a>)
          when 1 then %(<a class="x" rel="noopener" href='#{href}'>link</a>)
          when 2 then %(<A HREF="#{href}">upper</A>)
          else "<p>plain text #{i}</p>"
          end
        end
        html = parts.join(" ")

        # First domain
        expected_first = begin
          m = html.match(/<a\s+href="([^"]+)"/i)
          m ? URI.parse(m[1]).host : nil
        rescue URI::Error
          nil
        end
        native_first = described_class.spam_extract_first_html_link_domain(html)
        actual_first = native_first == false ? nil : native_first
        expect(actual_first).to eq(expected_first), "first domain mismatch on iter #{i}: #{html.inspect}"

        # All domains
        limit = rng.rand(0..5)
        expected_all = if html.strip.empty? || html.exclude?("<a") || limit <= 0
                         []
                       else
                         seen = {}
                         out = []
                         html.to_enum(:scan, /<a\s+[^>]*href=(['"])(.*?)\1/i).each do
                           host = begin
                             URI.parse(Regexp.last_match(2)).host&.downcase
                           rescue URI::Error
                             nil
                           end
                           next if host.blank? || seen[host]

                           seen[host] = true
                           out << host
                           break if out.size >= limit
                         end
                         out
                       end
        actual_all = described_class.spam_extract_html_link_domains(html, limit)
        expect(actual_all).to eq(expected_all), "all domains mismatch on iter #{i}: #{html.inspect}"
      end
    end

    it "matches Spam::Handler.text_has_phishing_or_signup_cues? across edge cases and 1,000 randomized inputs" do
      expect(described_class.spam_text_has_phishing_or_signup_cues(nil, nil)).to be(false)
      expect(described_class.spam_text_has_phishing_or_signup_cues("   ", "<a href='x'>x</a>")).to be(false)
      expect(described_class.spam_text_has_phishing_or_signup_cues("𝘿𝙚𝙫 𝙎𝙪𝙥𝙥𝙤𝙧𝙩", nil)).to be(true)
      expect(described_class.spam_text_has_phishing_or_signup_cues("Official notice\nfor dev", nil)).to be(false)
      expect(described_class.spam_text_has_phishing_or_signup_cues("Official notice for dev", nil)).to be(true)
      # Out-of-domain NFKC text (non-obfuscated superscript) defers to Ruby
      expect(described_class.spam_text_has_phishing_or_signup_cues("x² + y² = z²", nil)).to be_nil

      rng = Random.new(424_246)
      snippets = [
        "Hello developer", "Dev", "dev.to", "Forem", "support", "team", "staff", "admins",
        "help desk", "verification", "official", "account", "community", "mandatory",
        "require", "of your account", "deadline", "restricted access", "log in via the link",
        "confirm your identity", "sign up", "now", "for free", "to claim", "register",
        "create a free account today", "tr.ee/dev-to", "bit.ly/abc_1", "https://example.com",
        "claim your", "free account", "\n", " ", "normal", "rust", "rails", "Suрроrt"
      ]
      htmls = [nil, "", "<p>text</p>", '<p><a href="https://example.com">click</a></p>']
      1_000.times do |i|
        text = Array.new(rng.rand(1..7)) { snippets.sample(random: rng) }.join(" ")
        html = htmls.sample(random: rng)

        expected = if text.strip.empty?
                     false
                   elsif text.match?(obfuscated_regexp) || text.match?(mixed_script_regexp)
                     true
                   else
                     norm = text.gsub(zero_width_regexp, "").unicode_normalize(:nfkc)
                       .gsub(confusable_regexp, confusable_chars)
                     norm.match?(platform_impersonation_pattern) ||
                       norm.match?(phishing_or_signup_pattern) ||
                       norm.match?(shortener_link_pattern) ||
                       ((html.to_s.include?("<a") || norm.match?(%r{https?://}i)) &&
                        norm.match?(linked_signup_cue_pattern))
                   end

        actual = described_class.spam_text_has_phishing_or_signup_cues(text, html)
        expect(actual).to eq(expected), "phishing cues mismatch on iter #{i}: text=#{text.inspect} html=#{html.inspect}"
      end
    end

    it "matches Spam::Handler.profile_spam_trigger_term_match? across edge cases and 1,000 randomized inputs" do
      edge_results = [
        described_class.spam_profile_trigger_term_match(nil),
        described_class.spam_profile_trigger_term_match("   "),
        described_class.spam_profile_trigger_term_match("Best Casino Deals"),
        described_class.spam_profile_trigger_term_match("Escorts and casinos"),
        described_class.spam_profile_trigger_term_match("prostitution ring"),
        described_class.spam_profile_trigger_term_match("Abetting a friend"),
        described_class.spam_profile_trigger_term_match("Escorted deployments"),
        described_class.spam_profile_trigger_term_match("x² developer"),
        described_class.spam_profile_trigger_term_match("ж\u200Bcasino"),
        described_class.spam_profile_trigger_term_match("casino\u200Bж"),
        described_class.spam_text_has_phishing_or_signup_cues("ж\u200Bregister", '<a href="https://ex.com">x</a>'),
        described_class.spam_extract_first_html_link_domain('<a href="https://example.com/#one#two">x</a>'),
        described_class.spam_extract_html_link_domains('<a href="https://example.com/#one#two">x</a>', 25),
        described_class.spam_extract_first_html_link_domain('<a href="https://example.com/#one%23two">x</a>'),
      ]
      expect(edge_results).to eq([false, false, true, true, true, false, false, nil, nil, nil, nil, nil, nil,
                                  "example.com"])

      rng = Random.new(424_247)
      snippets = [
        "Senior Engineer", "buy links", "buying links", "backlinks", "link building",
        "seo services", "casino", "casinos", "gambling", "betting", "abetting",
        "escort", "escorts", "escorted", "prostitution", "porn", "onlyfans",
        "crypto pump", "forex signals", "loan shark", "loan sharks",
        "Dev Support Team", "Official account of community", "security desk",
        "Girls Who Code", "Suрроrt", "🚀", " ", "\n"
      ]
      1_000.times do |i|
        text = Array.new(rng.rand(1..5)) { snippets.sample(random: rng) }.join(" ")
        expected = if text.strip.empty?
                     false
                   elsif text.match?(obfuscated_regexp) || text.match?(mixed_script_regexp)
                     true
                   else
                     norm = text.gsub(zero_width_regexp, "").unicode_normalize(:nfkc)
                       .gsub(confusable_regexp, confusable_chars).downcase
                     norm.match?(platform_impersonation_pattern) ||
                       profile_spam_trigger_terms.any? do |term|
                         pat = term == "prostitut" ? /\b#{Regexp.escape(term)}\w*\b/ : /\b#{Regexp.escape(term)}s?\b/
                         norm.match?(pat)
                       end
                   end
        actual = described_class.spam_profile_trigger_term_match(text)
        expect(actual).to eq(expected), "profile trigger mismatch on iter #{i}: text=#{text.inspect}"
      end
    end
  end

  describe ".agent_pages_* pipeline kernels" do
    let(:excluded_prefixes) do
      %w[
        /api /admin /assets /packs /rails /sidekiq /users /bb /bb_tabulations /ahoy
        /search /stories /sidebars /async_info /notifications /reactions /comments
        /follows /internal /sitemaps /sitemap- /up /health /favicon.ico /robots.txt
        /llms.txt /manifest.json /serviceworker.js
      ]
    end
    let(:excluded_ext_regex) do
      /\.(?:js|css|png|jpe?g|gif|webp|svg|ico|woff2?|ttf|eot|xml|json|txt|rss|atom|map)\z/i
    end

    let(:legacy_excluded_path) do
      lambda do |path|
        return true if path.nil? || path.to_s.strip.empty?

        normalized = path.to_s.downcase
        return true if excluded_ext_regex.match?(normalized)

        excluded_prefixes.any? do |prefix|
          if prefix.end_with?("-") || prefix.include?(".")
            normalized.start_with?(prefix)
          else
            normalized == prefix || normalized.start_with?("#{prefix}/")
          end
        end
      end
    end

    let(:legacy_simplify_liquid_tags) do
      lambda do |markdown|
        return markdown unless markdown.include?("{%")

        placeholders = []
        nonce = "TESTNONCE"
        store = lambda do |segment|
          token = "\u0000FOREM_CODE_#{nonce}_#{placeholders.length}\u0000"
          placeholders << [token, segment]
          token
        end

        output = []
        in_fence = false
        fence_char = nil
        fence_len = 0
        buffer = []
        markdown.lines.each do |line|
          if !in_fence && (match = line.match(/\A {0,3}(`{3,}|~{3,})/))
            fence_char = match[1][0]
            fence_len = match[1].length
            if fence_char == "`" && line[match.end(0)..].include?("`")
              output << line
              next
            end
            in_fence = true
            buffer = [line]
          elsif in_fence
            buffer << line
            if line.match?(/\A {0,3}#{Regexp.escape(fence_char)}{#{fence_len},}[ \t]*\r?\n?\z/)
              output << store.call(buffer.join)
              in_fence = false
              buffer = []
            end
          else
            output << line
          end
        end
        output << store.call(buffer.join) if in_fence && buffer.any?
        masked = output.join

        inline_result = +""
        cursor = 0
        while (open_match = /`+/.match(masked, cursor))
          backslashes = 0
          pos = open_match.begin(0) - 1
          while pos >= 0 && masked[pos] == "\\"
            backslashes += 1
            pos -= 1
          end
          if backslashes.odd?
            inline_result << masked[cursor..open_match.begin(0)]
            cursor = open_match.begin(0) + 1
            next
          end

          ticks = open_match[0]
          close_match = /(?<!`)#{Regexp.escape(ticks)}(?!`)/.match(masked, open_match.end(0))
          unless close_match
            inline_result << masked[cursor...open_match.end(0)]
            cursor = open_match.end(0)
            next
          end

          inline_result << masked[cursor...open_match.begin(0)]
          inline_result << store.call(masked[open_match.begin(0)...close_match.end(0)])
          cursor = close_match.end(0)
        end
        inline_result << masked[cursor..]

        result = inline_result.dup
        result.gsub!(/\{%-?\s*cta\s+(\S+?)\s*-?%\}(.*?)\{%-?\s*endcta\s*-?%\}/im) do
          url = Regexp.last_match(1).delete("\"'")
          label = Regexp.last_match(2).strip
          label = url if label.empty?
          "[#{label}](#{url})"
        end
        result.gsub!(/\{%-?\s*details\s+(.*?)\s*-?%\}/i) { "\n**#{Regexp.last_match(1).strip}**\n" }
        result.gsub!(/\{%-?\s*enddetails\s*-?%\}/i, "\n")
        result.gsub!(/\{%-?\s*youtube\s+([^\s%]+)\s*-?%\}/i) do
          id = Regexp.last_match(1).delete("\"'")
          "[YouTube Video](https://www.youtube.com/watch?v=#{id})"
        end
        result.gsub!(/\{%-?\s*github\s+([^\s%]+)\s*-?%\}/i) do
          repo = Regexp.last_match(1).delete("\"'")
          url = repo.start_with?("http") ? repo : "https://github.com/#{repo}"
          "[GitHub: #{repo}](#{url})"
        end
        result.gsub!(/\{%-?\s*gist\s+([^\s%]+)\s*-?%\}/i) do
          gist = Regexp.last_match(1).delete("\"'")
          url = gist.start_with?("http") ? gist : "https://gist.github.com/#{gist}"
          "[GitHub Gist](#{url})"
        end
        embed_names = %w[
          embed link podcast vimeo codepen codesandbox slideshare stackblitz
          twitch twitter tweet bluesky mastodon reddit spotify loom
        ].join("|")
        result.gsub!(/\{%-?\s*(?:#{embed_names})\s+([^\s%]+)[^%]*%\}/i) do
          target = Regexp.last_match(1).delete("\"'")
          target.start_with?("http://", "https://", "/") ? "[#{target}](#{target})" : target
        end

        placeholders.reverse_each { |token, segment| result = result.gsub(token) { segment } }
        result
      end
    end

    let(:legacy_tidy_markdown) do
      lambda do |markdown|
        markdown
          .to_s
          .gsub("\r\n", "\n")
          .tr("\u00A0", " ")
          .gsub(/^[ \t]+$/, "")
          .gsub(/([ \t]+)\n/) { Regexp.last_match(1).end_with?("  ") ? "  \n" : "\n" }
          .gsub(/\n{3,}/, "\n\n")
          .strip
      end
    end

    let(:legacy_insert_markdown_ad) do
      lambda do |body_markdown, ad_block, target_paragraph|
        ad = ad_block.to_s.strip
        return body_markdown if ad.blank?
        return ad if body_markdown.to_s.blank?
        return "#{ad}\n\n#{body_markdown}" if target_paragraph <= 0

        blocks = []
        current = []
        fence_char = nil
        fence_len = 0
        body_markdown.gsub("\r\n", "\n").each_line do |raw_line|
          line = raw_line.chomp
          if fence_char
            current << line
            if line.match?(/\A[ \t]*#{Regexp.escape(fence_char)}{#{fence_len},}[ \t]*\z/)
              fence_char = nil
              fence_len = 0
            end
            next
          end
          if (match = /\A[ \t]*(`{3,}|~{3,})/.match(line))
            fence_char = match[1][0]
            fence_len = match[1].length
            current << line
            next
          end
          if line.strip.empty?
            if current.any?
              blocks << current.join("\n")
              current = []
            end
          else
            current << line
          end
        end
        blocks << current.join("\n") if current.any?

        seen = 0
        insert_idx = blocks.length
        blocks.each_with_index do |block, idx|
          trimmed = block.strip
          next if trimmed.empty? ||
            trimmed.start_with?("#", "```", "~~~", "<!--") ||
            trimmed.match?(/\A(?:-{3,}|\*{3,}|_{3,})\z/)

          seen += 1
          if seen == target_paragraph
            insert_idx = idx + 1
            break
          end
        end
        blocks.insert(insert_idx, ad)
        blocks.join("\n\n")
      end
    end

    let(:legacy_insert_html_ad) do
      lambda do |body_html, ad_html, target_paragraph|
        fragment = Nokogiri::HTML5.fragment(body_html)
        paragraphs = fragment.children.select { |n| n.element? && n.name == "p" && n.text.strip.present? }
        if paragraphs.length >= target_paragraph
          paragraphs[target_paragraph - 1].add_next_sibling("\n#{ad_html}\n")
        else
          fragment.add_child("\n#{ad_html}")
        end
        fragment.to_html.strip
      end
    end

    it "matches AgentPages::Config.excluded_path? across edge cases and 1,000 randomized paths" do
      edge_cases = [nil, "", "   \t\n ", "/api/v1/articles", "/API", "/apiary/post",
                    "/ben/hello.PNG", "/sitemap-posts.xml", "/ben/my-post"]
      actual_edges = edge_cases.map { |p| described_class.agent_pages_excluded_path(p) }
      expect(actual_edges).to eq([true, true, true, true, true, false, true, true, false])
      # Non-ASCII paths defer to Ruby so Unicode case-folding (`K`, `ſ`) matches Ruby's downcase/regex
      expect(described_class.agent_pages_excluded_path("/pac\u212As/app")).to be_nil
      expect(described_class.agent_pages_excluded_path("/foo.j\u017F")).to be_nil
      expect(AgentPages::Config.excluded_path?("/pac\u212As/app")).to be(true)
      expect(AgentPages::Config.excluded_path?("/foo.j\u017F")).to be(true)
      expect(AgentPages::Config.respond_to?(:legacy_excluded_path?)).to be(false)

      rng = Random.new(424_248)
      segments = %w[
        api admin assets packs users stories bb comments search t ben dev
        sitemap-0 robots.txt llms.txt favicon.ico post-123 image.png style.CSS
        data.json feed.rss apiary usersguide
      ]
      1_000.times do |i|
        path = "/#{Array.new(rng.rand(1..3)) { segments.sample(random: rng) }.join('/')}"
        path = path.upcase if rng.rand < 0.2
        actual = described_class.agent_pages_excluded_path(path)
        expected = legacy_excluded_path.call(path)
        expect(actual).to eq(expected), "excluded_path mismatch on iter #{i}: path=#{path.inspect}"
      end
    end

    it "returns original String with zero allocation when simplify_liquid_tags has no Liquid tags" do
      plain = "Plain article body with `inline code` and 🚀 emoji."
      result = described_class.agent_pages_simplify_liquid_tags(plain)
      expect(result).to equal(plain)
    end

    it "handles details/embed/NUL/CR edge cases and defers out-of-domain Liquid tags to Ruby", :aggregate_failures do
      details_nl = "{% details Summary\n%}Body{% enddetails %}"
      expect(described_class.agent_pages_simplify_liquid_tags(details_nl)).to eq(
        legacy_simplify_liquid_tags.call(details_nl),
      )

      nested_cta = "{% cta https://example.com %} Check {% youtube abc %} {% endcta %}"
      expect(described_class.agent_pages_simplify_liquid_tags(nested_cta)).to be_nil
      expect(described_class.agent_pages_normalize_markdown_body(nested_cta)).to be_nil

      code_details = "{% details Use `%}` here %}Body{% enddetails %}"
      expect(described_class.agent_pages_simplify_liquid_tags(code_details)).to be_nil
      expect(AgentPages::HtmlConverter.normalize_article_markdown(code_details)).to eq(
        legacy_tidy_markdown.call(legacy_simplify_liquid_tags.call(code_details)),
      )

      nested_embed = "{% embed https://example.test {% youtube abc %} %}"
      expect(described_class.agent_pages_simplify_liquid_tags(nested_embed)).to be_nil
      expect(AgentPages::HtmlConverter.normalize_article_markdown(nested_embed)).to eq(
        legacy_tidy_markdown.call(legacy_simplify_liquid_tags.call(nested_embed)),
      )

      long_s_details = "{% detail\u017F Summary %}Body{% enddetails %}"
      expect(described_class.agent_pages_simplify_liquid_tags(long_s_details)).to be_nil
      expect(AgentPages::HtmlConverter.normalize_article_markdown(long_s_details)).to eq(
        legacy_tidy_markdown.call(legacy_simplify_liquid_tags.call(long_s_details)),
      )

      fence_arg_embed = "{% embed\n```\ncode\n```\n%}"
      expect(described_class.agent_pages_simplify_liquid_tags(fence_arg_embed)).to be_nil
      expect(AgentPages::HtmlConverter.normalize_article_markdown(fence_arg_embed)).to eq(
        legacy_tidy_markdown.call(legacy_simplify_liquid_tags.call(fence_arg_embed)),
      )
    end

    it "handles NUL stripping, Unicode front matter, double CR fences, and HTML5 edge cases", :aggregate_failures do
      expect(described_class.agent_pages_tidy_markdown("\0Hello\0")).to eq("Hello")
      unicode_fm = "\u2003---\ntitle: Example\n---\n\nBody text"
      expect(AgentPages::HtmlConverter.normalize_article_markdown(unicode_fm)).to eq("Body text")

      cr_body = "```rb\nx\r\n```\r\r\n\r\nFirst.\r\n\r\nSecond."
      expect(described_class.agent_pages_insert_markdown_ad(cr_body, "AD", 1)).to eq(
        legacy_insert_markdown_ad.call(cr_body, "AD", 1),
      )
      expect(described_class.agent_pages_insert_markdown_ad("First.", "\u2003", 1)).to eq(
        legacy_insert_markdown_ad.call("First.", "\u2003", 1),
      )
      expect(described_class.agent_pages_insert_markdown_ad("\u2003", "AD", 1)).to eq(
        legacy_insert_markdown_ad.call("\u2003", "AD", 1),
      )

      ad = "<aside data-forem-agent-ad=\"true\">\n<p>Ad</p>\n</aside>"
      em_space_html = "<p>\u2003</p>\n\n<p>First.</p>\n\n<p>Second.</p>"
      expect(described_class.agent_pages_insert_html_ad(em_space_html, ad, 1)).to eq(
        legacy_insert_html_ad.call(em_space_html, ad, 1),
      )

      out_of_domain = [
        "<p>Unclosed",
        "<!-- c --><p>Hi</p>",
        "<p>Entity &nbsp; here</p>",
        "<p>Raw\u00A0nbsp</p>",
        "<p><div>block in p</div></p>",
        "<table><tr><td>implicit tbody</td></tr></table>",
        "<table><p>Moved</p><tbody><tr><td>Cell</td></tr></tbody></table><p>First</p>",
        "<pre>\nleading newline</pre><p>Hi</p>",
        "<p  class=\"x\">extra attr space</p>",
        "<p class=\"a\" class=\"b\">dup attr</p>",
        "<body><p>wrapper</p></body>",
        "<p>CR\r\n</p>",
      ]
      expect(out_of_domain.map { |h| described_class.agent_pages_insert_html_ad(h, ad, 1) }).to all(be_nil)
      expect(described_class.agent_pages_insert_html_ad("<p>Zero</p>", ad, 0)).to be_nil
      expect(described_class.agent_pages_insert_html_ad("<p>Hi</p>", "<aside><br/></aside>", 1)).to be_nil
      expect(
        described_class.agent_pages_insert_html_ad(
          "<table><tbody><tr><td>Cell</td></tr></tbody></table><p class=\"a\">First</p>",
          ad,
          1,
        ),
      ).to eq(
        legacy_insert_html_ad.call(
          "<table><tbody><tr><td>Cell</td></tr></tbody></table><p class=\"a\">First</p>",
          ad,
          1,
        ),
      )
    end

    it "matches legacy simplify, tidy, and normalize_markdown_body across 1,000 randomized inputs" do
      rng = Random.new(424_249)
      chunks = [
        "Hello world  \nSecond line \nThird\t\n   \n\n\nFourth\u00A0line",
        "Watch {% youtube dQw4w9WgXcQ %} now!",
        "{% GITHUB \"forem/forem\" %}",
        "{% gist 'https://gist.github.com/user/123' %}",
        "{% cta https://dev.to/challenges %} Join Now {% endcta %}",
        "{% cta https://dev.to/empty %}   {% endcta %}",
        "{% details Click to expand %}\nInside details\n{% enddetails %}",
        "{% embed https://example.com/post extra %}",
        "{% link /ben/hello %}",
        "{% twitter 123456 %}",
        "Inline `{% youtube inline_skip %}` and escaped \\` {% youtube real_id %}",
        "```ruby\n{% youtube fenced_skip %}\nputs 'hi'\n```",
        "~~~liquid\n{% github skip/me %}\n~~~",
        "Unicode 🚀 日本語\r\nTrailing spaces   \r\n\r\n\r\nEnd",
      ]

      1_000.times do |i|
        doc = Array.new(rng.rand(1..6)) { chunks.sample(random: rng) }.join("\n\n")

        actual_simplify = described_class.agent_pages_simplify_liquid_tags(doc)
        expected_simplify = legacy_simplify_liquid_tags.call(doc)
        expect(actual_simplify).not_to be_nil, "simplify unexpectedly deferred on iter #{i}: doc=#{doc.inspect}"
        expect(actual_simplify).to eq(expected_simplify), "simplify mismatch on iter #{i}: doc=#{doc.inspect}"

        actual_tidy = described_class.agent_pages_tidy_markdown(doc)
        expected_tidy = legacy_tidy_markdown.call(doc)
        expect(actual_tidy).to eq(expected_tidy), "tidy mismatch on iter #{i}: doc=#{doc.inspect}"

        actual_norm = described_class.agent_pages_normalize_markdown_body(doc)
        expected_norm = legacy_tidy_markdown.call(expected_simplify)
        expect(actual_norm).not_to be_nil, "normalize unexpectedly deferred on iter #{i}: doc=#{doc.inspect}"
        expect(actual_norm).to eq(expected_norm), "normalize mismatch on iter #{i}: doc=#{doc.inspect}"
      end
    end

    it "matches legacy insert_markdown_ad across 1,000 randomized documents and placements" do
      rng = Random.new(424_250)
      blocks = [
        "## Section Heading",
        "### Subheading",
        "First paragraph with **bold** and 🚀.",
        "Second paragraph\nspanning two lines.",
        "---",
        "***",
        "___",
        "<!-- html comment -->",
        "```ruby\ndef hello\n\n  puts 'world'\nend\n```",
        "~~~\ncode block\n\nstill code\n~~~",
        "Final paragraph text.",
      ]
      ads = ["", "  ", "Sponsored: **Acme**", "Line 1\n\nLine 2"]

      1_000.times do |i|
        sep = rng.rand < 0.3 ? "\r\n\r\n" : "\n\n"
        body = Array.new(rng.rand(0..7)) { blocks.sample(random: rng) }.join(sep)
        ad = ads.sample(random: rng)
        target = rng.rand(0..5)

        actual = described_class.agent_pages_insert_markdown_ad(body, ad, target)
        expected = legacy_insert_markdown_ad.call(body, ad, target)
        expect(actual).to eq(expected), "insert_markdown_ad mismatch on iter #{i}: target=#{target}"
      end
    end

    it "matches Nokogiri::HTML5 legacy insert_html_ad across 1,000 randomized HTML documents" do
      require "nokogiri"
      rng = Random.new(424_251)
      elements = [
        "<h2>Heading</h2>",
        "<p>Plain paragraph with &quot;quotes&quot; and &#39;apostrophes&#39; &amp; &lt;tags&gt;.</p>",
        "<p>Second <strong>formatted</strong> <a href=\"https://example.com?a=1&amp;b=2\">link</a>.</p>",
        "<p><img src=\"https://cdn.example.com/a.png\" alt=\"img\"></p>",
        "<p>   </p>",
        "<pre><code class=\"ruby\">puts &quot;hi&quot;\n</code></pre>",
        "<hr>",
        "<ul>\n<li>Item 1</li>\n<li>Item 2</li>\n</ul>",
        "<blockquote>\n<p>Quoted paragraph</p>\n</blockquote>",
      ]
      ad_html = "<aside data-forem-agent-ad=\"true\" data-ad-source=\"billboard\">\n<p>Sponsored</p>\n</aside>"

      1_000.times do |i|
        body_html = Array.new(rng.rand(1..7)) { elements.sample(random: rng) }.join("\n\n")
        target = rng.rand(1..5)

        actual = described_class.agent_pages_insert_html_ad(body_html, ad_html, target)
        expected = legacy_insert_html_ad.call(body_html, ad_html, target)
        expect(actual).to eq(expected), "insert_html_ad mismatch on iter #{i}: target=#{target}"
      end
    end
  end

  describe ".strip_highlight_panels & .sanitize_feed_html" do
    let(:legacy_plain_html) do
      lambda do |html|
        return html unless html.include?("highlight__panel")

        doc = Nokogiri::HTML.fragment(html)
        doc.search(".highlight__panel").each(&:remove)
        doc.to_html(save_with: Nokogiri::XML::Node::SaveOptions::AS_HTML)
      end
    end

    let(:legacy_sanitize_feed_html) do
      require "nokogiri"
      require "rails-html-sanitizer"

      sanitizer = Rails::HTML5::SafeListSanitizer.new
      scrubber = FeedMarkdownScrubber.new

      lambda do |html|
        sanitizer.sanitize(legacy_plain_html.call(html), scrubber: scrubber).to_str
      end
    end

    it "returns nil for non-UTF-8 or non-String inputs" do
      expect(described_class.strip_highlight_panels(nil)).to be_nil
      expect(described_class.strip_highlight_panels(123)).to be_nil
      expect(described_class.strip_highlight_panels(+"<p>hi</p>".b)).to be_nil
      expect(described_class.sanitize_feed_html(nil)).to be_nil
      expect(described_class.sanitize_feed_html(123)).to be_nil
      expect(described_class.sanitize_feed_html(+"<p>hi</p>".b)).to be_nil
    end

    it "borrows the original String with zero mutation when highlight__panel is absent" do
      html = "<p>Plain &amp; clean 🚀</p>"
      result = described_class.strip_highlight_panels(html)
      expect(result).to eq(html)
      expect(result.object_id).to eq(html.object_id)
    end

    it "matches FeedMarkdownScrubber policy across every allowed tag and attribute" do
      tag_samples = {
        "br" => "<br>",
        "col" => "<table><colgroup><col></colgroup><tbody><tr><td>x</td></tr></tbody></table>",
        "colgroup" => "<table><colgroup><col></colgroup><tbody><tr><td>x</td></tr></tbody></table>",
        "dd" => "<dl><dd>x</dd></dl>",
        "dt" => "<dl><dt>x</dt></dl>",
        "iframe" => '<iframe src="https://example.com"></iframe>',
        "img" => '<img src="https://example.com/a.png" alt="a">',
        "li" => "<ul><li>x</li></ul>",
        "table" => "<table><tbody><tr><td>x</td></tr></tbody></table>",
        "tbody" => "<table><tbody><tr><td>x</td></tr></tbody></table>",
        "td" => "<table><tbody><tr><td>x</td></tr></tbody></table>",
        "tfoot" => "<table><tfoot><tr><td>x</td></tr></tfoot></table>",
        "th" => "<table><thead><tr><th>x</th></tr></thead></table>",
        "thead" => "<table><thead><tr><th>x</th></tr></thead></table>",
        "tr" => "<table><tbody><tr><td>x</td></tr></tbody></table>"
      }
      MarkdownProcessor::AllowedTags::FEED.each do |tag|
        sample = tag_samples.fetch(tag, "<#{tag}>x</#{tag}>")
        expect(described_class.sanitize_feed_html(sample)).to eq(legacy_sanitize_feed_html.call(sample)),
                                                              "tag parity mismatch for <#{tag}>"
      end

      uri_attrs = %w[href src]
      MarkdownProcessor::AllowedAttributes::FEED.each do |attr|
        val = uri_attrs.include?(attr) ? "https://example.com/a" : "ok"
        sample = %(<a #{attr}="#{val}" data-drop="1">x</a>)
        expect(described_class.sanitize_feed_html(sample)).to eq(legacy_sanitize_feed_html.call(sample)),
                                                              "attribute parity mismatch for #{attr}"
      end

      expect(described_class.sanitize_feed_html('<img src="\u00A0" alt="nbsp">'.gsub("\\u00A0", "\u00A0")))
        .to eq(legacy_sanitize_feed_html.call("<img src=\"\u00A0\" alt=\"nbsp\">"))
      expect(described_class.sanitize_feed_html("<img src=\"\x0B\" alt=\"vtab\">"))
        .to eq(legacy_sanitize_feed_html.call("<img src=\"\x0B\" alt=\"vtab\">"))
      expect(described_class.sanitize_feed_html("<pre>&#10;code</pre>"))
        .to eq(legacy_sanitize_feed_html.call("<pre>&#10;code</pre>"))
      expect(described_class.sanitize_feed_html("<pre>&#x0A;code</pre>"))
        .to eq(legacy_sanitize_feed_html.call("<pre>&#x0A;code</pre>"))
      expect(described_class.sanitize_feed_html('<p class="highlight&#95;&#95;panel">Keep me</p>'))
        .to eq(legacy_sanitize_feed_html.call('<p class="highlight&#95;&#95;panel">Keep me</p>'))
    end

    it "defers out-of-domain HTML constructs to Ruby (returns nil)" do
      out_of_domain = [
        '<a href="javascript:alert(1)">click</a>',
        '<a href="java`script:alert(1)">backtick</a>',
        '<a href=" #top">space</a>',
        "<script>alert(1)</script>",
        "<table><tr><td>implicit tbody</td></tr></table>",
        "<p>unclosed paragraph",
        "<p>hi<center>closes p</center></p>",
        '<p class="highlight__panel"><div>Keep me</div></p>',
        "<p>One<br.note>Two</p>",
        "<!-- note --!><p>Keep</p><!-- end -->",
        "<b><i>misnested</b></i>",
        "<p>&mdash; entity</p>",
        "<p>nul\0byte</p>",
        "\uFEFF<p>bom</p>",
        '<iframe src="https://example.com">fallback</iframe>',
        "<pre><div class=\"highlight__panel\">x</div>\ncode</pre>",
        '<a href="https://example.com/café">x</a><div class="highlight__panel">y</div>',
        "<div class=\"a\fhighlight__panel\">y</div>",
        '<div class="highlight__panel"><iframe></div></iframe></div>',
      ]

      expect(out_of_domain.map { |html| described_class.sanitize_feed_html(html) }).to all(be_nil)
      expect(
        described_class.strip_highlight_panels(
          '<a href="https://example.com/café">x</a><div class="highlight__panel">y</div>',
        ),
      ).to be_nil
      expect(
        described_class.strip_highlight_panels('<input disabled=""><div class="highlight__panel">x</div>'),
      ).to be_nil
      expect(
        described_class.strip_highlight_panels('<p class="highlight__panel"><div>Keep me</div></p>'),
      ).to be_nil
      expect(
        described_class.strip_highlight_panels('<div><p>a</p><div class="highlight__panel">x</div><p>b</p></div>'),
      ).to eq(legacy_plain_html.call('<div><p>a</p><div class="highlight__panel">x</div><p>b</p></div>'))
      expect(
        described_class.strip_highlight_panels('<p>Keep</p ><div class="highlight__panel">x</div>'),
      ).to eq(legacy_plain_html.call('<p>Keep</p ><div class="highlight__panel">x</div>'))
    end

    it "matches legacy_plain_html across 1,000 randomized code-block HTML documents" do
      require "nokogiri"
      rng = Random.new(424_252)
      chunks = [
        "<p>Intro paragraph with &amp; and &lt;code&gt; 🚀</p>",
        '<div class="highlight js-code-highlight">' \
        '<pre class="highlight ruby"><code><span class="k">def</span> foo</code></pre>' \
        '<div class="highlight__panel js-actions-panel">' \
        '<div class="highlight__panel-action js-fullscreen-code-action">' \
        '<svg xmlns="http://www.w3.org/2000/svg" width="20px" height="20px">' \
        '<title>Enter fullscreen</title><path d="M16 3h6"></path></svg>' \
        '</div></div></div>',
        '<h2>Heading <a href="https://dev.to/guide">Guide</a></h2>',
        "<ul>\n<li>Item 1</li>\n<li>Item 2 with <strong>bold</strong></li>\n</ul>",
        "<blockquote><p>Quoted text</p></blockquote>",
        '<p><img src="https://media.dev.to/a.png" alt="Diagram"></p>',
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(1..6)) { chunks.sample(random: rng) }.join("\n")
        actual = described_class.strip_highlight_panels(html)
        expected = legacy_plain_html.call(html)
        expect(actual).not_to be_nil, "strip_highlight_panels unexpectedly deferred on iter #{i}"
        expect(actual).to eq(expected), "strip_highlight_panels mismatch on iter #{i}"
      end
    end

    it "matches legacy_sanitize_feed_html across 1,000 randomized article HTML documents" do
      rng = Random.new(424_253)
      chunks = [
        "<p>Hello <em>world</em> &amp; &nbsp; \u00A0 &apos;quotes&apos; 🚀</p>",
        '<div class="highlight js-code-highlight">' \
        '<pre class="highlight ruby"><code><span class="nb">puts</span> "hi"</code></pre>' \
        '<div class="highlight__panel js-actions-panel">' \
        '<div class="highlight__panel-action"><svg viewBox="0 0 24 24"><path d="M0 0"/></svg></div>' \
        '</div></div>',
        '<a href="#section-1"><h2>Anchor Heading</h2></a>',
        '<a href="https://dev.to/post?a=1&amp;b=2#top" target="_blank" data-foo="drop" data-lang="en">Link</a>',
        "<a>Plain anchor</a>",
        '<figure><picture><source srcset="x.webp">' \
        '<img src="https://cdn.example.com/1.png" alt="a &amp; &quot;b&quot;" loading="lazy"/>' \
        '</picture><figcaption>Caption</figcaption></figure>',
        '<img src="" alt="blank src"><br/>',
        '<svg xmlns="http://www.w3.org/2000/svg"><path d="M1 1"/><text>ignored</text></svg>',
        "<!-- HTML comment --><section><p>Inside section</p></section>",
        '<iframe src="https://example.com/embed" credentialless sandbox></iframe>',
        "<table>\n<thead>\n<tr>\n<th>Col A</th>\n<th>Col B</th>\n</tr>\n</thead>\n" \
        "<tbody>\n<tr>\n<td>1</td>\n<td>2</td>\n</tr>\n</tbody>\n</table>",
        "<pre>\ncode line 1\r\ncode line 2\n</pre>",
        '<div class="crayons-notice" data-alert="note"><p>Note body</p></div>',
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..7)) { chunks.sample(random: rng) }.join("\n")
        actual = described_class.sanitize_feed_html(html)
        expected = legacy_sanitize_feed_html.call(html)
        expect(actual).not_to be_nil, "sanitize_feed_html unexpectedly deferred on iter #{i}: html=#{html.inspect}"
        expect(actual).to eq(expected), "sanitize_feed_html mismatch on iter #{i}: html=#{html.inspect}"
      end
    end
  end

  describe ".sanitize_rendered_markdown and HTML5 allowlist sanitizers" do
    let(:safe_list_sanitizer) { Rails::HTML5::SafeListSanitizer.new }
    let(:rendered_markdown_scrubber) { RenderedMarkdownScrubber.new }
    let(:embed_friendly_scrubber) { DetailsTag::EmbedFriendlyScrubber.new }

    let(:transcript_tags) { AgentSessionRenderers::MarkdownRenderer::ALLOWED_TAGS }
    let(:transcript_attrs) { AgentSessionRenderers::MarkdownRenderer::ALLOWED_ATTRS }

    it "returns nil for non-UTF-8 or non-String inputs" do
      expect(described_class.sanitize_rendered_markdown(nil)).to be_nil
      expect(described_class.sanitize_rendered_markdown(123)).to be_nil
      expect(described_class.sanitize_rendered_markdown(+"<p>hi</p>".b)).to be_nil
      expect(described_class.sanitize_embed_friendly_markdown(nil)).to be_nil
      expect(described_class.sanitize_transcript_html(nil)).to be_nil
      expect(described_class.sanitize_html_allowlist(nil, %w[p], %w[href])).to be_nil
      expect(described_class.sanitize_html_allowlist("<p>hi</p>", "p", %w[href])).to be_nil
    end

    it "matches RenderedMarkdownScrubber on codeblocks, table alignments, liquid attrs, and video tags" do
      samples = [
        '<div class="highlight"><pre class="highlight ruby" onclick="alert(1)">' \
        '<code class="highlight" onmouseover="alert(2)">' \
        '<span class="k" onclick="alert(3)">def</span></code></pre></div>',
        '<div class="highlight"> <pre class="highlight ruby"><code>x</code></pre></div>',
        '<div><div class="highlight"><pre class="highlight"><code>x</code></pre></div></div>',
        '<code><div><span class="k">x</span></div></code>',
        '<table><tbody><tr><td style="text-align: center" colspan="2">x</td></tr></tbody></table>',
        '<table><thead><tr><th colspan="2" style="background: red; text-align: right">h</th></tr></thead></table>',
        '<table><tbody><tr><td style="text-align: expression(alert(1))">x</td></tr></tbody></table>',
        '<p style="text-align: center">x</p>',
        '<pre data-lang="mermaid"><code>graph TD;</code></pre>',
        '<pre class="mermaid"><code>graph TD;</code></pre>',
        '<img class="highlight" src="https://example.com/x.png" onerror="alert(1)">',
        '<pre class="highlight {% cta %}"><code class="highlight"><span class="k {% raw %}">x</span></code></pre>',
        '<video src="https://example.com/v.mp4" poster="https://example.com/p.jpg" ' \
        'preload="metadata" controls playsinline muted loop autoplay></video>',
      ]

      samples.each do |html|
        expected = safe_list_sanitizer.sanitize(html, scrubber: rendered_markdown_scrubber).to_str
        actual = described_class.sanitize_rendered_markdown(html)
        expect(actual).to eq(expected), "mismatch for #{html.inspect}"
      end
    end

    it "defers out-of-domain HTML constructs to Ruby (returns nil)" do
      out_of_domain = [
        '<svg xmlns="http://www.w3.org/2000/svg"><circle r="5"/></svg>',
        '<a href="javascript:alert(1)">xss</a>',
        '<a name="foo bar">anchor</a>',
        "<script>alert(1)</script>",
        "<table><tr><td>implicit tbody</td></tr></table>",
        "<p>unclosed",
        "<p>&mdash;</p>",
        "<p>nul\0byte</p>",
        "\uFEFF<p>bom</p>",
        '<p fill="url(#x)">svg ref attr</p>',
        '<p xmlns="http://www.w3.org/1999/xhtml">ns</p>',
        '<image src="https://example.com/a.png"></image>',
        '<div class="highlight"><!-- c --><pre>x</pre></div>',
        '<div class="highlight"><bogus></bogus><pre>x</pre></div>',
        '<div class="highlight"><div class="x"><pre>a</pre></div></div>',
        "<p #{(0..400).map { |k| "a#{k}=\"1\"" }.join(' ')}>wide</p>",
      ]

      expect(out_of_domain.map { |html| described_class.sanitize_rendered_markdown(html) }).to all(be_nil)
      expect(described_class.sanitize_html_allowlist("<nobr>a<nobr>b</nobr></nobr>", %w[nobr], [])).to be_nil
      expect(described_class.sanitize_html_allowlist("<mglyph>x</mglyph>", %w[mglyph], [])).to be_nil
      expect(described_class.sanitize_html_allowlist("<malignmark>x</malignmark>", %w[malignmark], [])).to be_nil
      expect(
        described_class.sanitize_html_allowlist(
          '<use xlink:href="https://example.com"></use>', %w[use], %w[xlink:href]
        ),
      ).to be_nil
      expect(
        described_class.sanitize_html_allowlist("<p>a<!-- keep -->b</p>", %w[p comment], []),
      ).to be_nil
    end

    it "matches RenderedMarkdownScrubber across 1,000 randomized rendered markdown documents" do
      rng = Random.new(424_254)
      chunks = [
        "<p>Hello <strong>world</strong> &amp; &nbsp; \u00A0 &apos;quotes&apos; 🚀</p>",
        '<div class="highlight"><pre class="highlight ruby" data-lang="ruby">' \
        '<code class="highlight"><span class="k">def</span> <span class="nf">hi</span>; end</code></pre></div>',
        '<div class="highlight"> <pre class="highlight"><code>not top-level pre</code></pre></div>',
        '<div class="wrapper"><p>Stripped div</p></div>',
        '<table><thead><tr><th style="text-align: left">A</th>' \
        '<th style="background: red; text-align: center" colspan="2">B</th></tr></thead>' \
        '<tbody><tr><td style="text-align: right">1</td>' \
        '<td style="color: blue">2</td><td>3</td></tr></tbody></table>',
        '<a href="https://dev.to/guide?x=1&amp;y=2" rel="noopener" name="sec-1" target="_blank">Guide</a>',
        '<img src="https://media.dev.to/img.png" alt="Diagram &amp; &quot;chart&quot;" ' \
        'width="800" height="400" loading="lazy">',
        '<video src="https://cdn.example.com/v.mp4" poster="https://cdn.example.com/p.jpg" ' \
        'preload="none" controls muted></video>',
        '<blockquote data-alert="note" data-alert-label="Note"><p>Callout</p></blockquote>',
        '<pre class="highlight {% raw %}"><code class="highlight"><span class="s {% endraw %}">ok</span></code></pre>',
        "<!-- comment --><hr><br><kbd>Ctrl</kbd>+<mark>C</mark>",
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..7)) { chunks.sample(random: rng) }.join("\n")
        expected = safe_list_sanitizer.sanitize(html, scrubber: rendered_markdown_scrubber).to_str
        actual = described_class.sanitize_rendered_markdown(html)
        expect(actual).not_to be_nil, "sanitize_rendered_markdown unexpectedly deferred on iter #{i}: #{html.inspect}"
        expect(actual).to eq(expected), "sanitize_rendered_markdown mismatch on iter #{i}: #{html.inspect}"
      end
    end

    it "matches DetailsTag::EmbedFriendlyScrubber across 1,000 randomized embed HTML documents" do
      rng = Random.new(424_255)
      chunks = [
        '<div class="ltag_embed"><p class="lead">Embedded card</p></div>',
        '<div class="video-wrap"><iframe src="https://www.youtube.com/embed/abc" ' \
        'loading="lazy" allowfullscreen></iframe></div>',
        '<div class="highlight"><pre class="highlight js">' \
        '<code class="highlight"><span class="kd">const</span> x = 1;</code></pre></div>',
        '<table><tbody><tr><td style="text-align: center" class="cell">ok</td></tr></tbody></table>',
        '<a href="https://dev.to" class="crayons-link" onclick="evil()">DEV</a>',
        '<img src="https://media.dev.to/a.png" alt="pic" loading="lazy" class="pic">',
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..6)) { chunks.sample(random: rng) }.join("\n")
        expected = safe_list_sanitizer.sanitize(html, scrubber: embed_friendly_scrubber).to_str
        actual = described_class.sanitize_embed_friendly_markdown(html)
        expect(actual).not_to be_nil, "embed_friendly unexpectedly deferred on iter #{i}: #{html.inspect}"
        expect(actual).to eq(expected), "sanitize_embed_friendly_markdown mismatch on iter #{i}: #{html.inspect}"
      end
    end

    it "matches AgentSessionRenderers::MarkdownRenderer allowlist across 1,000 randomized transcript messages" do
      rng = Random.new(424_256)
      chunks = [
        '<h2 id="msg-1-heading">Heading</h2>',
        '<p>Text with <a href="https://example.com" target="_blank" rel="noopener" data-drop="1">link</a> &amp; 🚀</p>',
        '<pre class="highlight ruby"><code><span class="k">def</span> <span class="nf">f</span>; ' \
        '<span class="agent-session-redacted">[REDACTED]</span>; end</code></pre>',
        '<div class="box"><svg><path d="M0 0"/></svg><span>ok</span></div>',
        "<table><thead><tr><th>Col</th></tr></thead><tbody><tr><td>Val</td></tr></tbody></table>",
        "<ul><li>One</li><li><strong>Two</strong></li></ul><hr>",
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..6)) { chunks.sample(random: rng) }.join("\n")
        expected = safe_list_sanitizer.sanitize(html, tags: transcript_tags, attributes: transcript_attrs).to_str
        actual = described_class.sanitize_transcript_html(html)
        expect(actual).not_to be_nil, "sanitize_transcript_html unexpectedly deferred on iter #{i}: #{html.inspect}"
        expect(actual).to eq(expected), "sanitize_transcript_html mismatch on iter #{i}: #{html.inspect}"
      end
    end

    it "matches Rails::HTML5::SafeListSanitizer for custom allowlists via sanitize_html_allowlist" do
      tags = MarkdownProcessor::AllowedTags::MARKDOWN_PROCESSOR_DEFAULT
      attrs = MarkdownProcessor::AllowedAttributes::MARKDOWN_PROCESSOR
      html = '<p class="drop">Hello <strong>world</strong> <a href="https://dev.to" target="_blank">link</a> ' \
             '<img src="https://media.dev.to/a.png" alt="a" width="100"></p><div>hoisted</div>'
      expected = safe_list_sanitizer.sanitize(html, tags: tags, attributes: attrs).to_str
      expect(described_class.sanitize_html_allowlist(html, tags, attrs)).to eq(expected)
    end

    it "matches Rails::HTML5::SafeListSanitizer across 1,000 randomized documents and allowlists" do
      rng = Random.new(424_257)
      allowlists = [
        [MarkdownProcessor::AllowedTags::MARKDOWN_PROCESSOR_DEFAULT,
         MarkdownProcessor::AllowedAttributes::MARKDOWN_PROCESSOR],
        [MarkdownProcessor::AllowedTags::MARKDOWN_PROCESSOR_LIMITED, []],
        [MarkdownProcessor::AllowedTags::EMAIL_SURVEY,
         MarkdownProcessor::AllowedAttributes::EMAIL_SURVEY],
        [[], []],
      ]
      chunks = [
        '<p class="lead">Hello <strong>world</strong> &amp; <em>friends</em> 🚀</p>',
        '<a href="https://example.com/a?x=1&amp;y=2" target="_blank" rel="noopener" title="t">link</a>',
        '<img src="https://example.com/a.png" alt="pic" width="100" onerror="x()">',
        '<div class="box"><span data-x="1">nested</span> <code>code()</code></div>',
        "<ul><li>One</li><li><b>Two</b> <i>three</i> <u>four</u></li></ul>",
        "<blockquote><p>Quote</p></blockquote><br><hr>",
        "<h2>Heading</h2><!-- comment --><del>gone</del> <strike>old</strike>",
      ]

      1_000.times do |i|
        tags, attrs = allowlists.sample(random: rng)
        html = Array.new(rng.rand(0..6)) { chunks.sample(random: rng) }.join("\n")
        expected = safe_list_sanitizer.sanitize(html, tags: tags, attributes: attrs).to_str
        actual = described_class.sanitize_html_allowlist(html, tags, attrs)
        expect(actual).not_to be_nil, "sanitize_html_allowlist unexpectedly deferred on iter #{i}: #{html.inspect}"
        expect(actual).to eq(expected), "sanitize_html_allowlist mismatch on iter #{i} (tags=#{tags.inspect}): " \
                                        "#{html.inspect}"
      end
    end
  end

  describe "Comment & Article HTML save/validation kernels" do
    let(:legacy_strip_url) do
      lambda do |url|
        copy = url.dup
        copy.sub!(%r{https://}, "") if copy.include?("https://")
        copy.sub!(%r{http://}, "")  if copy.include?("http://")
        copy.sub!(/www./, "")       if copy.include?("www.")
        copy = copy.truncate(37) unless copy.include?(" ")
        copy
      end
    end

    let(:legacy_shorten_urls) do
      uri_regexp = %r{\A(?:https?://)?.+?(?::\d+)?\z}x
      lambda do |html|
        doc = Nokogiri::HTML.fragment(html)
        doc.css("a").each do |anchor|
          next if anchor.inner_html.include?("<img")

          urls = anchor.content.scan(uri_regexp).flatten
          anchor_content = anchor.content
          urls.each do |url|
            anchor_content.sub!(/#{Regexp.escape(url)}/, legacy_strip_url.call(url))
          end
          anchor.inner_html = anchor.inner_html.sub(/#{Regexp.escape(anchor.content)}/, anchor_content)
        end
        doc.to_html
      end
    end

    let(:legacy_body_has_content) do
      media_regex = /<(img|iframe|video|audio|object|embed|script)(>|\s)/i
      full_sanitizer = Rails::HTML5::FullSanitizer.new
      lambda do |html|
        next true if html.match?(media_regex)

        text_content = full_sanitizer.sanitize(html)
        text_content = CGI.unescapeHTML(text_content).strip
        text_content.present?
      end
    end

    let(:legacy_count_mentioned_user_links) do
      lambda do |html|
        Nokogiri::HTML(html).css(".mentioned-user").size
      end
    end

    it "matches Comment#strip_url across edge cases and 1,000 randomized URLs", :aggregate_failures do
      edge_cases = [
        "",
        "https://example.com",
        "http://www.example.com/path",
        "https://www.longdomain.example.com/#{'a' * 60}",
        "wwwXwww.example.com",
        "https://www\nwww.example.com",
        "https://http://www.example.com",
        "httphttps://://example.com",
        "Does not truncate text with spaces #{'x' * 80}",
        "#{'a' * 34}😀bbbbb",
        "a" * 37,
        "a" * 38,
        "https://",
      ]

      edge_cases.each do |url|
        expect(described_class.shorten_comment_url_text(url)).to eq(legacy_strip_url.call(url))
      end

      rng = Random.new(424_258)
      prefixes = ["", "https://", "http://", "https://www.", "http://www.", "www.", "wwwXwww.", "https://http://"]
      bodies = [
        "example.com", "dev.to/posts/123", "longurl.com/#{'x' * 50}", "a b c #{'y' * 50}",
        "#{'z' * 30}🚀#{'q' * 10}", "日本語.jp/#{'あ' * 40}", "path?a=1&b=2", ""
      ]

      1_000.times do |i|
        url = "#{prefixes.sample(random: rng)}#{bodies.sample(random: rng)}"
        expected = legacy_strip_url.call(url)
        actual = described_class.shorten_comment_url_text(url)
        expect(actual).to eq(expected), "shorten_comment_url_text mismatch on iter #{i}: #{url.inspect}"
      end

      expect(described_class.shorten_comment_url_text(nil)).to be_nil
      expect(described_class.shorten_comment_url_text("abc".b)).to be_nil
    end

    it "matches Comment#shorten_urls! across edge cases, out-of-domain deferrals, and 1,000 randomized fragments",
       :aggregate_failures do
      long_url = "https://longurl.com/#{'x' * 80}?#{'y' * 40}"
      samples = [
        "",
        "<p>No links here at all.</p>\n",
        "<p>Hello <a href=\"#{long_url}\" rel=\"nofollow\">#{long_url}</a></p>\n",
        "<p>Hello <a href=\"#{long_url}\" rel=\"nofollow\"><strong>#{long_url}</strong></a></p>\n",
        "<p><a href=\"#{long_url}\">Does not truncate text with spaces #{'x' * 80}</a></p>\n",
        "<p><a href=\"#{long_url}\"><img src=\"https://example.com/a.png\" alt=\"a\"></a></p>\n",
        "<p><a href=\"/alice\" class=\"mentioned-user\">@alice</a></p>\n",
        "<p><a href=\"https://example.com\">line1\nline2</a></p>\n",
        "<p><a href=\"https://example.com\"><b>https://</b>longurl.com/#{'z' * 50}</a></p>\n",
        ActiveSupport::SafeBuffer.new("<p>Safe <a href=\"#{long_url}\">#{long_url}</a></p>\n"),
      ]

      samples.each do |html|
        actual = described_class.shorten_comment_urls(html)
        expect(actual).not_to be_nil, "unexpectedly deferred: #{html.inspect}"
        expect(actual).to eq(legacy_shorten_urls.call(html))
      end

      # Out-of-domain inputs defer cleanly to Ruby Nokogiri
      expect(described_class.shorten_comment_urls("<p><a href='https://example.com'>https://example.com</a></p>"))
        .to be_nil
      expect(described_class.shorten_comment_urls("<p>unclosed")).to be_nil
      expect(described_class.shorten_comment_urls("<ul><li>Item 1</li><li>Item 2</li></ul>")).to be_nil
      expect(described_class.shorten_comment_urls("<p><a href=\"/x\">https://example.com/a\\b</a></p>")).to be_nil
      expect(described_class.shorten_comment_urls("<p><a href=\"/x\">a\\\\b</a></p>")).to be_nil
      expect(described_class.shorten_comment_urls("<p><a href=\"/x\">a\\\\b\nc</a></p>")).to be_nil
      expect(described_class.shorten_comment_urls("<p><a href=\"/x\">https://example.com/a&amp;b</a></p>")).to be_nil

      rng = Random.new(424_259)
      chunks = [
        "<p>Plain comment text with <strong>bold</strong> and <code>code</code>.</p>",
        "<p>Link: <a href=\"#{long_url}\" rel=\"nofollow\">#{long_url}</a></p>",
        "<p>Formatted: <a href=\"#{long_url}\" rel=\"nofollow\"><em>#{long_url}</em></a></p>",
        "<p>Short: <a href=\"https://dev.to\" rel=\"nofollow\">https://dev.to</a></p>",
        "<p>Spaces: <a href=\"https://dev.to\" rel=\"nofollow\">Read the full article here #{'a' * 50}</a></p>",
        "<p>Image link: <a href=\"https://dev.to\"><img src=\"https://dev.to/a.png\" alt=\"pic\"></a></p>",
        "<p>Mention: <a class=\"mentioned-user\" href=\"/alice\">@alice</a> 🚀</p>",
        "<p>Unicode: <a href=\"https://example.com\" rel=\"nofollow\">https://www.日本語.jp/#{'あ' * 40}</a></p>",
        "<ul>\n<li>Item 1</li>\n<li><a href=\"https://www.example.com/abc\">https://www.example.com/abc</a></li>\n</ul>",
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..5)) { chunks.sample(random: rng) }.join("\n")
        expected = legacy_shorten_urls.call(html)
        actual = described_class.shorten_comment_urls(html)
        expect(actual).not_to be_nil, "shorten_comment_urls unexpectedly deferred on iter #{i}: #{html.inspect}"
        expect(actual).to eq(expected), "shorten_comment_urls mismatch on iter #{i}: #{html.inspect}"
      end
    end

    it "matches Comment#body_has_content across edge cases, out-of-domain deferrals, and 1,000 randomized inputs",
       :aggregate_failures do
      exact_cases = [
        ["", false],
        ["<p></p>", false],
        ["<p>   \n\t  </p>", false],
        ["<hr>", false],
        ["<p><strong> </strong></p>", false],
        ["<p>Hello world</p>", true],
        ["<p><strong>Bold</strong></p>", true],
        ["<p><img src=\"https://example.com/a.png\"></p>", true],
        ["<p><IFRAME src=\"https://example.com\"></IFRAME></p>", true],
        ["<p><video controls></video></p>", true],
        ["<p>🚀</p>", true],
        [ActiveSupport::SafeBuffer.new("<p>Safe buffer content</p>"), true],
      ]

      exact_cases.each do |html, expected|
        expect(described_class.comment_html_has_content(html)).to eq(expected)
        expect(legacy_body_has_content.call(html)).to eq(expected)
      end

      # Out-of-domain inputs defer cleanly to Ruby
      expect(described_class.comment_html_has_content("<p>&nbsp;</p>")).to be_nil
      expect(described_class.comment_html_has_content("<p>&#32;</p>")).to be_nil
      expect(described_class.comment_html_has_content("<style>body { color: red; }</style>")).to be_nil
      expect(described_class.comment_html_has_content("<!-- hidden -->")).to be_nil

      rng = Random.new(424_260)
      fragments = [
        "<p></p>",
        "<p>   </p>",
        "<p><strong> </strong></p>",
        "<hr>",
        "<br>",
        "<p>Hello world!</p>",
        "<p><em>Italic</em> text 🚀</p>",
        "<p><img src=\"https://example.com/x.png\" alt=\"\"></p>",
        "<p><video src=\"x.mp4\"></video></p>",
        "<p><audio src=\"x.mp3\"></audio></p>",
        "<p><a href=\"https://dev.to\" title=\"a > b\"></a></p>",
        "<p>&nbsp;</p>",
        "<p>&#32;</p>",
        "<!-- comment -->",
        "<style>.x{}</style>",
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..5)) { fragments.sample(random: rng) }.join("\n")
        expected = legacy_body_has_content.call(html)
        actual = described_class.comment_html_has_content(html)
        resolved = actual.nil? ? expected : actual
        expect(resolved).to eq(expected), "comment_html_has_content mismatch on iter #{i}: #{html.inspect}"
      end
    end

    it "matches Nokogiri .mentioned-user counting across edge cases and 1,000 randomized HTML documents",
       :aggregate_failures do
      exact_cases = [
        ["", 0],
        ["<p>No mentions here, don&#39;t parse!</p>", 0],
        ["<p>Literal mentioned-user text</p>", 0],
        ['<p><a class="MENTIONED-USER" href="/x">@x</a></p>', 0],
        ['<p><a class="mentioned-user" href="/alice">@alice</a></p>', 1],
        ["<p><a class='foo mentioned-user bar' href='/bob'>@bob</a></p>", 1],
        ['<details><summary>Open</summary><a class="mentioned-user" href="/a">@a</a></details>', 1],
        [ActiveSupport::SafeBuffer.new('<p><a class="mentioned-user" href="/a">@a</a></p>'), 1],
      ]

      exact_cases.each do |html, expected|
        expect(described_class.count_mentioned_user_links(html)).to eq(expected)
        expect(legacy_count_mentioned_user_links.call(html)).to eq(expected)
      end

      # Out-of-domain inputs defer cleanly to Nokogiri
      expect(described_class.count_mentioned_user_links('<a class="mentioned&#45;user" href="/x">@x</a>')).to be_nil
      expect(described_class.count_mentioned_user_links('<!-- <a class="mentioned-user"></a> -->')).to be_nil
      expect(described_class.count_mentioned_user_links('<a class=mentioned-user href="/x">@x</a>')).to be_nil
      expect(described_class.count_mentioned_user_links('<script><a class="mentioned-user"></a></script>')).to be_nil
      expect(described_class.count_mentioned_user_links("<a class=\"foo\fmentioned-user\">x</a>")).to be_nil
      expect(described_class.count_mentioned_user_links("<a\vclass=\"mentioned-user\">x</a>")).to be_nil
      expect(described_class.count_mentioned_user_links('<a.foo class="mentioned-user">x</a.foo>')).to be_nil
      expect(described_class.count_mentioned_user_links('<p>x</p><body class="mentioned-user">y</body>')).to be_nil
      expect(described_class.count_mentioned_user_links('<p>x</p><html class="mentioned-user">y</html>')).to be_nil
      expect(described_class.count_mentioned_user_links("<a class=\"mentioned-user\0\">x</a>")).to be_nil
      expect(described_class.comment_html_has_content("<p>\u00A0</p>")).to be_nil
      expect(described_class.comment_html_has_content("\uFEFF<p></p>")).to be_nil
      expect(described_class.comment_html_has_content('<p title="<img src=x>"></p>')).to be_nil
      expect(described_class.comment_html_has_content('<p a=1"b>hi<p c=2">')).to be_nil

      rng = Random.new(424_261)
      chunks = [
        "<p>Regular paragraph with <code>don&#39;t</code> and <strong>bold</strong>.</p>",
        '<p>Hi <a class="mentioned-user" href="/alice">@alice</a>!</p>',
        "<p>CC <a class='crayons-link mentioned-user extra' href='/bob'>@bob</a></p>",
        '<p>Not a match <a class="not-mentioned-user" href="/c">@c</a></p>',
        '<div class="liquid-comment"><a class="mentioned-user" href="/d">@d</a></div>',
        '<details><summary>Info</summary><span class="mentioned-user">@e</span></details>',
        "<p>Plain text mentioning mentioned-user without any tag</p>",
        '<a class="mentioned&#45;user" href="/f">@f</a>',
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(0..6)) { chunks.sample(random: rng) }.join("\n")
        expected = legacy_count_mentioned_user_links.call(html)
        actual = described_class.count_mentioned_user_links(html)
        resolved = actual.nil? ? expected : actual
        expect(resolved).to eq(expected), "count_mentioned_user_links mismatch on iter #{i}: #{html.inspect}"
      end
    end
  end

  describe "SVG icon sanitization and validation" do
    before do
      require "loofah"
      require "active_support/core_ext/object/blank"
      require "active_support/core_ext/enumerable"
      require_relative "../../app/sanitizers/svg_icon_scrubber"
    end

    let(:legacy_safe_attr) do
      lambda do |name, value|
        SvgIconScrubber.__send__(:legacy_safe_attribute_value?, name, value)
      end
    end

    # Pure-Ruby reference oracle independent of ForemNative.svg_safe_attribute_value so
    # differential specs catch shared regressions between the native and Loofah paths.
    let(:with_pure_ruby_attr_check) do
      lambda do |&block|
        allow(described_class).to receive(:svg_safe_attribute_value).and_return(nil)
        begin
          block.call
        ensure
          allow(described_class).to receive(:svg_safe_attribute_value).and_call_original
        end
      end
    end

    let(:legacy_sanitize_svg) do
      lambda do |svg|
        return "" if svg.blank?

        with_pure_ruby_attr_check.call { SvgIconScrubber.__send__(:legacy_sanitize, svg.to_s) }
      end
    end

    let(:legacy_valid_svg) do
      lambda do |svg|
        return false if svg.blank?

        with_pure_ruby_attr_check.call { SvgIconScrubber.__send__(:legacy_valid_svg?, svg.to_s) }
      end
    end

    it "matches SvgIconScrubber.safe_attribute_value? across edge cases and 1,000 randomized inputs",
       :aggregate_failures do
      exact_cases = [
        ["xmlns", "http://www.w3.org/2000/svg", true],
        ["xmlns", "  http://www.w3.org/2000/svg\n", true],
        ["xmlns", "http://example.com/svg", false],
        ["XMLNS", "http://example.com/svg", true],
        ["fill", "url(#clip0)", true],
        ["clip-path", "url('#clip_0-1:2.3')", true],
        ["fill", 'url( "#grad1" )', true],
        ["fill", "url(https://evil.com/x)", false],
        ["fill", "url(#bad id)", false],
        ["fill", "javascript:alert(1)", false],
        ["fill", "java\tscript:alert(1)", false],
        ["fill", "java\uFFFDscript:alert(1)", false],
        ["fill", "vbscript:msgbox(1)", false],
        ["fill", "data:image/svg+xml,hi", false],
        ["fill", "metadata:ok", true],
        ["d", "M0 0h24v24H0z", true],
        ["class", "crayons-icon emoji 🔥", true],
      ]

      exact_cases.each do |name, value, expected|
        expect(described_class.svg_safe_attribute_value(name, value)).to eq(expected)
        expect(legacy_safe_attr.call(name, value)).to eq(expected)
      end

      # Non-ASCII word/punctuation boundary immediately before URI schemes defers to Ruby Onigmo `\b`
      ["caféjavascript:alert(1)", "αvbscript:1", "—javascript:alert(1)"].each do |val|
        expect(described_class.svg_safe_attribute_value("fill", val)).to be_nil
        expect(SvgIconScrubber.safe_attribute_value?("fill", val)).to eq(legacy_safe_attr.call("fill", val))
      end

      rng = Random.new(424_262)
      names = %w[xmlns fill stroke clip-path mask filter d class viewBox id]
      values = [
        "http://www.w3.org/2000/svg",
        " http://www.w3.org/2000/svg ",
        "http://evil.example/svg",
        "#FFAC33",
        "none",
        "url(#clip0)",
        "url('#paint0_linear_1:2')",
        'url("#id-1.2")',
        "url(https://evil.example/x.svg#a)",
        "url(javascript:alert(1))",
        "javascript:alert(1)",
        "JaVa\tScRiPt:alert(1)",
        "vbscript:foo",
        "data:text/html,hi",
        "mydata:safe",
        "M18.364 15.536 16.95 14.12",
        "translate(4 4)",
        "",
      ]

      1_000.times do |i|
        name = names.sample(random: rng)
        value = values.sample(random: rng)
        expected = legacy_safe_attr.call(name, value)
        actual = described_class.svg_safe_attribute_value(name, value)
        expect(actual).to eq(expected),
                          "svg_safe_attribute_value mismatch on iter #{i}: #{name.inspect}=#{value.inspect}"
      end
    end

    it "matches SvgIconScrubber.sanitize and .valid_svg? on all repository SVG icons and 1,000 randomized SVGs",
       :aggregate_failures do
      repo_svgs = Dir[File.expand_path("../../app/assets/images/twemoji/*.svg", __dir__)] +
        [
          File.expand_path("../../app/assets/images/link.svg", __dir__),
          File.expand_path("../../app/assets/images/rainbowdev.svg", __dir__),
        ]
      expect(repo_svgs).not_to be_empty

      repo_svgs.each do |path|
        raw = File.read(path)
        expected_san = legacy_sanitize_svg.call(raw)
        expected_val = legacy_valid_svg.call(raw)

        native_san = described_class.sanitize_svg_icon(raw)
        native_val = described_class.valid_svg_icon(raw)

        expect(native_san).not_to be_nil, "expected native fast path for sanitize_svg_icon on #{path}"
        expect(native_val).not_to be_nil, "expected native fast path for valid_svg_icon on #{path}"
        expect(native_san).to eq(expected_san), "sanitize_svg_icon mismatch on #{path}"
        expect(native_val).to eq(expected_val), "valid_svg_icon mismatch on #{path}"
      end

      # Out-of-domain inputs defer cleanly to Loofah while SvgIconScrubber preserves parity
      wide_attrs = Array.new(401) { |idx| "a#{idx}=\"1\"" }.join(" ")
      wide_svg = "<svg><path #{wide_attrs}/></svg>"
      expect(described_class.sanitize_svg_icon(wide_svg)).to be_nil
      expect(described_class.valid_svg_icon(wide_svg)).to be_nil
      expect { SvgIconScrubber.sanitize(wide_svg) }.to raise_error(ArgumentError)
      expect { SvgIconScrubber.valid_svg?(wide_svg) }.to raise_error(ArgumentError)

      deferred_cases = [
        "<svg viewBox='0 0 24 24'><script>1</script><path d='M0 0'/></svg>",
        "<svg fill='java&#x09;script:alert(1)'></svg>",
        "<svg><title>a\u00A0b</title></svg>",
        "<svg foo='bar'>",
        "text <svg viewBox='0 0 24 24'></svg>",
        "<svg><path d=\"M0 0\"/></svg>\r\n",
        "<svg><path.foo/></svg>",
        "<svg><title><clipPath/></title></svg>",
        "<svg><desc><path d=\"M0 0\"/></desc></svg>",
        "\uFEFF<svg></svg>",
        "<svg><path fill=\"caféjavascript:alert(1)\"/></svg>",
        "<body><svg></svg></body>",
        "<svg><body></svg>",
        "<svg></svg>&#32;",
        "<svg></svg>&nbsp;",
      ]
      deferred_cases.each do |svg|
        snippet = svg[0, 80].inspect
        expect(described_class.sanitize_svg_icon(svg)).to be_nil, "expected sanitize_svg_icon nil for #{snippet}"
        expect(SvgIconScrubber.sanitize(svg)).to eq(legacy_sanitize_svg.call(svg)), "sanitize mismatch for #{snippet}"
        expect(SvgIconScrubber.valid_svg?(svg)).to eq(legacy_valid_svg.call(svg)), "valid_svg? mismatch for #{snippet}"
      end
      [
        "<svg><path.foo/></svg>",
        "<svg><title><clipPath/></title></svg>",
        "\uFEFF<svg></svg>",
        "<svg><path fill=\"caféjavascript:alert(1)\"/></svg>",
        "<body><svg></svg></body>",
        "<svg><body></svg>",
        "<svg></svg>&#32;",
        "<svg></svg>&nbsp;",
      ].each do |svg|
        expect(described_class.valid_svg_icon(svg)).to be_nil, "expected valid_svg_icon nil for #{svg[0, 80].inspect}"
      end

      rng = Random.new(424_263)
      root_attrs = [
        'xmlns="http://www.w3.org/2000/svg"',
        'viewBox="0 0 24 24"',
        "viewbox='0 0 44 44'",
        'width="24" height="24"',
        'class="nc-icon-wrapper"',
        'preserveAspectRatio="xMinYMin meet"',
        'onload="alert(1)"',
        'foo="bar"',
        'data-action="click->x#y"',
        'xml:base="https://example.com/"',
        'xmlns="http://evil.example/svg"',
        'd="a" d="b"',
        "fill",
      ]
      children = [
        '<path d="M0 0h24v24H0z" fill="#FFAC33"/>',
        '<circle cx="12" cy="12" r="10" stroke="#000" stroke-width="2"/>',
        '<defs><clippath id="c0"><rect width="24" height="24"/></clippath></defs>',
        '<g clip-path="url(\'#c0\')"><path d="M1 2" fill="url(#g1)"/></g>',
        '<lineargradient id="g1" gradientunits="userSpaceOnUse"><stop offset="0" stop-color="#fff"/></lineargradient>',
        '<filter id="f1"><fegaussianblur stddeviation="2"/></filter>',
        "<title>Icon &amp; Label &gt; 0</title>",
        "<!-- comment -->",
        '<path d="M0 0" fill="url(https://evil.example/x)"/>',
        '<path d="M0 0" onclick="1"/>',
        "<script>alert(1)</script>",
        "<foreignObject><div>hi</div></foreignObject>",
        "<animate attributeName='fill' to='red'/>",
      ]

      1_000.times do |i|
        selected_attrs = Array.new(rng.rand(0..4)) { root_attrs.sample(random: rng) }.join(" ")
        selected_children = Array.new(rng.rand(0..4)) { children.sample(random: rng) }.join("\n  ")
        prefix = rng.rand(8).zero? ? "  \n" : ""
        suffix = rng.rand(8).zero? ? "\n  " : ""
        svg = "#{prefix}<svg #{selected_attrs}>#{selected_children}</svg>#{suffix}"

        expected_san = legacy_sanitize_svg.call(svg)
        actual_san = described_class.sanitize_svg_icon(svg)
        resolved_san = actual_san.nil? ? expected_san : actual_san
        expect(resolved_san).to eq(expected_san), "sanitize_svg_icon mismatch on iter #{i}: #{svg.inspect}"
        expect(SvgIconScrubber.sanitize(svg)).to eq(expected_san)

        expected_val = legacy_valid_svg.call(svg)
        actual_val = described_class.valid_svg_icon(svg)
        resolved_val = actual_val.nil? ? expected_val : actual_val
        expect(resolved_val).to eq(expected_val), "valid_svg_icon mismatch on iter #{i}: #{svg.inspect}"
        expect(SvgIconScrubber.valid_svg?(svg)).to eq(expected_val)
      end
    end
  end

  describe ".simple_format_html and .sanitized_sidebar" do
    let(:view_helper) do
      require "action_view"
      require "rails-html-sanitizer"
      ActionView::Helpers::SanitizeHelper.sanitizer_vendor = Rails::HTML5::Sanitizer
      Class.new do
        include ActionView::Helpers::TextHelper
        include ActionView::Helpers::SanitizeHelper
        include ActionView::Helpers::TagHelper
        include ActionView::Helpers::OutputSafetyHelper
      end.new
    end

    let(:sidebar_tags) { MarkdownProcessor::AllowedTags::SIDEBAR }

    it "matches Rails simple_format and sanitized_sidebar across edge cases and 1,000 randomized inputs",
       :aggregate_failures do
      expect(sidebar_tags).to match_array(%w[b br em i p strike strong u])
      expect(described_class.simple_format_html(nil)).to eq("<p></p>")
      expect(described_class.sanitized_sidebar(nil)).to eq("<p></p>")
      expect(described_class.simple_format_html(123)).to be_nil
      expect(described_class.sanitized_sidebar(123)).to be_nil
      expect(described_class.simple_format_html((+"hi").force_encoding(Encoding::ASCII_8BIT))).to be_nil
      expect(described_class.sanitized_sidebar((+"hi").force_encoding(Encoding::ASCII_8BIT))).to be_nil

      # Out-of-domain HTML5 constructs defer cleanly to Ruby
      expect(described_class.sanitized_sidebar("<p>Nested</p>")).to be_nil
      expect(described_class.sanitized_sidebar("<b>Bold\n\nSplit</b>")).to be_nil
      expect(described_class.simple_format_html("<div>unclosed")).to be_nil

      # Canonical fast-path inputs must not silently fall back to nil
      [
        "Hello world",
        "Line 1\nLine 2\n\nPara 2",
        "Hello <b>bold</b> and <em>italic</em> and <a href=\"https://dev.to\">link</a>",
        "SafeBuffer <strong>ok</strong>".html_safe,
      ].each do |fast_input|
        expect(described_class.simple_format_html(fast_input)).not_to be_nil
        expect(described_class.sanitized_sidebar(fast_input)).not_to be_nil
      end

      edge_cases = [
        "",
        "   ",
        "\t\n\r\n",
        "Hello world",
        "Line 1\nLine 2",
        "Para 1\n\nPara 2",
        "Line 1\r\nLine 2\r\n\r\nPara 2",
        "Mac\rCR\r\rPara",
        "\nLeading newline",
        "Trailing newline\n",
        "A\n\n\nB",
        "A\n\n",
        "\n\nA",
        "A\n\n   \n\n",
        "Emoji 🚀 & 日本語\nNext line",
        "NBSP \u00A0 here",
        "\u00A0",
        "5 > 3 and 2 < 4",
        "Hello <b>bold</b> and <em>italic</em> and <a href=\"https://dev.to\">link</a>",
        "Hello <script>alert(1)</script> world",
        "<span class=\"x\">text</span>",
        "SafeBuffer <strong>ok</strong>".html_safe,
      ]

      edge_cases.each do |input|
        expected_sf = view_helper.simple_format(input).to_s
        actual_sf = described_class.simple_format_html(input)
        resolved_sf = actual_sf.nil? ? expected_sf : actual_sf
        expect(resolved_sf).to eq(expected_sf), "simple_format_html mismatch for #{input.inspect}"

        expected_ss = view_helper.sanitize(expected_sf, tags: sidebar_tags).to_s
        actual_ss = described_class.sanitized_sidebar(input)
        resolved_ss = actual_ss.nil? ? expected_ss : actual_ss
        expect(resolved_ss).to eq(expected_ss), "sanitized_sidebar mismatch for #{input.inspect}"
      end

      rng = Random.new(424_264)
      fragments = [
        "Ruby & Rust developer",
        "San Francisco, CA",
        "Building open-source tools 🚀",
        "日本語テキスト",
        "<b>bold</b>",
        "<strong>strong</strong>",
        "<em>emphasis</em>",
        "<i>italic</i>",
        "<u>underline</u>",
        "<strike>old</strike>",
        "<a href=\"https://dev.to/test\">dev.to</a>",
        "<a href=\"javascript:alert(1)\">bad</a>",
        "<span class=\"note\">note</span>",
        "<div onclick=\"x()\">div text</div>",
        "<img src=\"https://dev.to/a.png\" alt=\"pic\">",
        "a &amp; b &gt; c",
        "5 > 3",
        "a\u00A0b",
        "   ",
        "<br>",
      ]
      seps = [" ", "\n", "\r\n", "\r", "\n\n", "\n\n\n", "\r\n\r\n"]

      1_000.times do |i|
        text = Array.new(rng.rand(1..5)) { fragments.sample(random: rng) }
          .each_with_index
          .map { |frag, idx| idx.zero? ? frag : "#{seps.sample(random: rng)}#{frag}" }
          .join
        text = "\n#{text}" if rng.rand(8).zero?
        text = "#{text}\n\n" if rng.rand(8).zero?

        expected_sf = view_helper.simple_format(text).to_s
        actual_sf = described_class.simple_format_html(text)
        expect(actual_sf.nil? ? expected_sf : actual_sf)
          .to eq(expected_sf), "simple_format_html mismatch on iter #{i}: #{text.inspect}"

        expected_ss = view_helper.sanitize(expected_sf, tags: sidebar_tags).to_s
        actual_ss = described_class.sanitized_sidebar(text)
        expect(actual_ss.nil? ? expected_ss : actual_ss)
          .to eq(expected_ss), "sanitized_sidebar mismatch on iter #{i}: #{text.inspect}"
      end
    end
  end

  describe ".sanitize_comment_email" do
    let(:view_helper) do
      require "action_view"
      require "rails-html-sanitizer"
      ActionView::Helpers::SanitizeHelper.sanitizer_vendor = Rails::HTML5::Sanitizer
      Class.new { include ActionView::Helpers::SanitizeHelper }.new
    end

    let(:scrubber_class) { CommentEmailScrubber }

    it "matches CommentEmailScrubber across edge cases, out-of-domain inputs, and 1,000 randomized inputs",
       :aggregate_failures do
      scrubber = scrubber_class.new
      expect(scrubber.tags).to match_array(%w[strong em a p span])
      expect(scrubber.attributes).to match_array(%w[href])
      expect(described_class.sanitize_comment_email(nil)).to be_nil
      expect(described_class.sanitize_comment_email(123)).to be_nil
      expect(described_class.sanitize_comment_email((+"<p>hi</p>").force_encoding(Encoding::ASCII_8BIT))).to be_nil

      # Out-of-domain HTML5 constructs defer cleanly to Ruby
      expect(described_class.sanitize_comment_email("<script>alert(1)")).to be_nil
      expect(described_class.sanitize_comment_email("<script><!-- comment --></script>")).to be_nil
      expect(described_class.sanitize_comment_email("<style>body{color:red}</style><p>Hi</p>")).to be_nil
      expect(described_class.sanitize_comment_email("<p>unclosed")).to be_nil
      expect(described_class.sanitize_comment_email("<p><a href=\"javascript:alert(1)\">bad</a></p>")).to be_nil

      # HTML5 RAWTEXT <iframe> bodies must defer to Ruby so Nokogiri::HTML5 escapes them as inert text
      iframe_link = "<iframe><a href=\"https://evil.example\">click</a></iframe>"
      iframe_script = "<iframe><script>alert(1)</script></iframe>"
      expect(described_class.sanitize_comment_email(iframe_link)).to be_nil
      expect(described_class.sanitize_comment_email(iframe_script)).to be_nil
      expect(described_class.sanitize_comment_email("<p><iframe></iframe></p>")).to be_nil
      expect(view_helper.sanitize(iframe_link, scrubber: scrubber_class.new).to_s)
        .to eq("&lt;a href=\"https://evil.example\"&gt;click&lt;/a&gt;")
      expect(view_helper.sanitize(iframe_script, scrubber: scrubber_class.new).to_s)
        .to eq("&lt;script&gt;alert(1)&lt;/script&gt;")

      edge_cases = [
        "",
        "Plain text",
        "<p>Hello <strong>world</strong> and <a href=\"https://dev.to\">link</a></p>",
        "<p>Hello</p><script>alert(1)</script>",
        "<p></p>",
        "<p>   </p>",
        "<p><strong></strong></p>",
        "<p><strong></strong>text</p>",
        "<p><script>alert(1)</script></p>",
        "<p><img src=\"x.png\"></p>",
        "<p><br></p>",
        "<div><p>Inside div</p></div>",
        "<p><a href=\"https://dev.to\" class=\"foo\" target=\"_blank\">good</a></p>",
        "<p><span><!-- comment --></span></p>",
        "<p><span>text</span></p>",
        "<blockquote><p>Quoted <em>text</em></p></blockquote>",
        "<pre><code>const x = 1;</code></pre>",
        "<p>A &amp; B &lt; C &gt; D 🚀 日本語</p>",
        "<p>SafeBuffer <em>ok</em></p>".html_safe,
      ]

      edge_cases.each do |html|
        expected = view_helper.sanitize(html, scrubber: scrubber_class.new).to_s
        actual = described_class.sanitize_comment_email(html)
        expect(actual).not_to be_nil, "expected fast-path hit for #{html.inspect}"
        expect(actual).to eq(expected), "sanitize_comment_email mismatch for #{html.inspect}"
      end

      rng = Random.new(424_265)
      blocks = [
        "<p>Hello <strong>world</strong>!</p>",
        "<p><em>Italic</em> and <span>span</span></p>",
        "<p><a href=\"https://dev.to/post\" class=\"link\" rel=\"noopener\">Read more</a></p>",
        "<p><a href=\"javascript:alert(1)\">XSS</a></p>",
        "<p></p>",
        "<p>   </p>",
        "<p><strong></strong></p>",
        "<p><img src=\"https://dev.to/img.png\" alt=\"img\"></p>",
        "<p><br></p>",
        "<p><span><!-- hidden --></span></p>",
        "<script>alert('xss')</script>",
        "<p><script>evil()</script></p>",
        "<div><p>Wrapped paragraph</p></div>",
        "<blockquote><p>Quoted reply</p></blockquote>",
        "<pre><code>puts 1 + 2</code></pre>",
        "<ul><li>Item 1</li><li>Item 2</li></ul>",
        "<p>Entities &amp; &lt; &gt; &quot; 🚀</p>",
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(1..5)) { blocks.sample(random: rng) }.join("\n")
        expected = view_helper.sanitize(html, scrubber: scrubber_class.new).to_s
        actual = described_class.sanitize_comment_email(html)
        resolved = actual.nil? ? expected : actual
        expect(resolved).to eq(expected), "sanitize_comment_email mismatch on iter #{i}: #{html.inspect}"
      end
    end
  end

  describe ".agent_pages_match_user_agent" do
    let(:substring_tokens) do
      %w[
        gptbot chatgpt-user oai-searchbot oai-adsbot claudebot claude-user claude-searchbot
        claude-web claude-code anthropic-ai perplexitybot perplexity-user google-cloudvertexbot
        google-agent google-notebooklm google-gemininotebook googleagent-urlcontext
        gemini-deep-research google-read-aloud meta-externalagent meta-externalads meta-webindexer
        amazonbot amzn-searchbot azureai-searchbot mistralai-user cohere-ai
        cohere-training-data-crawler exasearchbot exauser duckassistbot duckduckbot bytespider
        tiktokspider yandexaccessibilitybot yandexadditional yandexmetrika yandexbot shapbot
        shap-user ai2bot manus-user iaskspider crawl4ai brightbot aranet-searchbot hanaleibot
        kunatocrawler petalbot rednote-websearch-bot qwantbot ccbot diffbot exabot timpibot
        youbot linkupbot keenable-user isonai-user
      ] + ["kangaroo bot", "yahoo! slurp"]
    end

    let(:substring_regex) do
      sorted = substring_tokens.sort_by { |t| [-t.length, t] }
      Regexp.new("(#{sorted.map { |t| Regexp.escape(t) }.join('|')})", Regexp::IGNORECASE)
    end

    let(:legacy_match) do
      lambda do |ua|
        return if ua.nil? || ua.strip.empty?
        return "google-gemini-app" if ua.casecmp?("Google")

        match = substring_regex.match(ua)
        match ? match[1].downcase : nil
      end
    end

    it "matches exact Google, non-matches, and defers non-ASCII or non-String inputs", :aggregate_failures do
      expect(described_class.agent_pages_match_user_agent("Google")).to eq("google-gemini-app")
      expect(described_class.agent_pages_match_user_agent("gOoGlE")).to eq("google-gemini-app")
      expect(described_class.agent_pages_match_user_agent("")).to be(false)
      expect(described_class.agent_pages_match_user_agent("   \t\n")).to be(false)
      expect(
        described_class.agent_pages_match_user_agent("Mozilla/5.0 (Windows NT 10.0) Chrome/130.0 Safari/537.36"),
      ).to be(false)
      expect(described_class.agent_pages_match_user_agent("Mozilla/5.0 Kangaroo")).to be_nil
      expect(described_class.agent_pages_match_user_agent(nil)).to be_nil
      expect(described_class.agent_pages_match_user_agent(123)).to be_nil
    end

    it "matches all 61 built-in substring agent tokens" do
      substring_tokens.each do |tok|
        ua = "Mozilla/5.0 (compatible; #{tok.upcase}/1.0; +https://example.com)"
        expect(described_class.agent_pages_match_user_agent(ua)).to eq(tok)
      end
    end

    it "matches legacy Onigmo regex across 1,000 randomized User-Agent strings" do
      rng = Random.new(424_266)
      browsers = [
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36",
        "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)",
        "Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)",
        "curl/8.7.1",
        "Google",
        "google",
        "GOOGLE ",
      ]
      1_000.times do |i|
        ua = case rng.rand(5)
             when 0
               browsers.sample(random: rng)
             when 1
               tok = substring_tokens.sample(random: rng)
               cased = tok.chars.map { |c| rng.rand(2).zero? ? c.upcase : c }.join
               "#{browsers.sample(random: rng)} #{cased}/2.0"
             when 2
               t1 = substring_tokens.sample(random: rng)
               t2 = substring_tokens.sample(random: rng)
               "Prefix #{t1} middle #{t2.upcase} suffix"
             when 3
               "Mozilla/5.0 #{Array.new(rng.rand(1..6)) { ('a'..'z').to_a.sample(random: rng) }.join}"
             else
               "CustomBot/#{rng.rand(1..9)}.#{rng.rand(0..9)} (compatible; #{substring_tokens.sample(random: rng)})"
             end

        expected = legacy_match.call(ua)
        actual = described_class.agent_pages_match_user_agent(ua)
        resolved = actual == false ? nil : actual
        expect(resolved).to eq(expected), "agent_pages_match_user_agent mismatch on iter #{i}: #{ua.inspect}"
      end
    end
  end

  describe ".agent_pages_sanitize_ad_html" do
    let(:allowed_tags) do
      %w[
        p br a strong b em i u s del code pre ul ol li blockquote
        h1 h2 h3 h4 h5 h6 hr span div img figure figcaption small sup sub
        table thead tbody tr th td
      ]
    end
    let(:allowed_attrs) { %w[href src alt title rel target width height] }
    let(:sanitizer) { Rails::HTML5::SafeListSanitizer.new }
    let(:scrubber) do
      Rails::HTML::PermitScrubber.new.tap do |s|
        s.tags = allowed_tags
        s.attributes = allowed_attrs
      end
    end

    let(:legacy_sanitize_ad_html) do
      lambda do |html|
        cleaned = sanitizer.sanitize(html.to_s, scrubber: scrubber).to_s
        next cleaned.strip unless cleaned.include?("href") || cleaned.include?("src") || cleaned.include?("<pre")

        frag = Nokogiri::HTML5.fragment(cleaned)
        url_attrs = %w[href src]
        frag.css("*").each do |node|
          url_attrs.each do |attr_name|
            attr = node.attribute(attr_name)
            next unless attr

            normalized = attr.value.to_s.gsub(/[\x00-\x1F\x7F]+/, "").strip
            allowed = attr_name == "href" ? %w[http https mailto] : %w[http https]
            safe = begin
              if normalized.empty? || normalized.start_with?("//")
                false
              else
                uri = URI.parse(normalized)
                uri.scheme.nil? || allowed.include?(uri.scheme.downcase)
              end
            rescue URI::Error
              false
            end
            attr.remove unless safe
          end
        end
        frag.to_html.strip
      end
    end

    it "sanitizes common ad HTML on the fast path and defers <pre> / unsafe schemes cleanly", :aggregate_failures do
      fast_cases = [
        "<p><strong>Plain Sponsor</strong></p>",
        '  <p><a href="https://partner.example.com/offer?bb=7" onclick="evil()">Safe HTTPS</a></p>  ',
        '<p><a href="/offers/7?bb=7#top">Rel</a> <a href="//evil.example.com/phish">ProtoRel</a></p>',
        '<img src="mailto:hello@example.com" alt="no"><img src="https://cdn.example.com/logo.png" alt="ok">',
        '<figure><img src="https://cdn.example.com/hero.png" width="300" height="200">' \
        '<figcaption>Cap</figcaption></figure>',
      ]
      fast_cases.each do |html|
        actual = described_class.agent_pages_sanitize_ad_html(html)
        expect(actual).not_to be_nil, "expected fast-path hit for #{html.inspect}"
        expect(actual).to eq(legacy_sanitize_ad_html.call(html))
      end

      deferred_cases = [
        "<pre>\n\nX</pre>",
        '<a href="javascript:alert(1)">XSS</a>',
        "<script>alert(1)</script><p>ok</p>",
        '<a href="ftp://evil.example/file">FTP</a>',
        '<a href="tel:+15551234567">Tel</a>',
        '<a href="http://example.com/a#b#c">MultiHash</a>',
        '<a href="/a#b#c">RelMultiHash</a>',
        '<a href="mailto:hello@example.com">ValidMailto</a>',
        '<a href="mailto:">EmptyMailto</a>',
        '<a href="mailto:foo/bar">BadMailtoSlash</a>',
        '<a href="mailto:foo@bar@baz">BadMailtoDoubleAt</a>',
        '<a href="http:relative">OpaqueHttp</a>',
      ]
      deferred_cases.each do |html|
        expect(described_class.agent_pages_sanitize_ad_html(html)).to be_nil, "expected nil for #{html.inspect}"
      end
      expect(described_class.agent_pages_sanitize_ad_html(nil)).to be_nil
    end

    it "matches legacy Loofah + Nokogiri::HTML5 ad sanitizer across 1,000 randomized fragments" do
      rng = Random.new(424_267)
      chunks = [
        "<p>Try <strong>Forem Cloud</strong> today!</p>",
        '<p><a href="https://partner.example.com/offer?bb=7&amp;ref=dev" target="_blank" ' \
        'rel="noopener">Learn more</a></p>',
        '<p><a href="mailto:hello@example.com" onclick="evil()">Email us</a></p>',
        '<p><a href="/offers/7?bb=7">Relative link</a></p>',
        '<p><a href="//evil.example.com/phish">Protocol relative</a></p>',
        '<p><a href="javascript:alert(1)">Bad JS</a></p>',
        '<p><a href="ftp://evil.example/file">FTP link</a></p>',
        '<p><a href="tel:+15551234567">Tel link</a></p>',
        '<p><a href="http://example.com/a#b#c">Multi hash</a></p>',
        '<p><a href="mailto:foo/bar">Malformed mailto</a></p>',
        '<p><img src="https://cdn.example.com/logo.png" alt="Logo" width="120" height="40"></p>',
        '<p><img src="mailto:bad@example.com" alt="Bad src"></p>',
        '<p><img src="data:image/svg+xml;base64,PHN2Zz4=" alt="Data URI"></p>',
        "<script>alert(1)</script>",
        "<svg onload=\"alert(1)\"></svg>",
        "<pre>\n\nCode</pre>",
        "<ul><li>Item <em>one</em></li><li>Item <code>two</code></li></ul>",
        "  <div><small>Sponsored &amp; verified</small></div>  ",
      ]

      1_000.times do |i|
        html = Array.new(rng.rand(1..5)) { chunks.sample(random: rng) }.join("\n")
        expected = legacy_sanitize_ad_html.call(html)
        actual = described_class.agent_pages_sanitize_ad_html(html)
        resolved = actual.nil? ? expected : actual
        expect(resolved).to eq(expected), "agent_pages_sanitize_ad_html mismatch on iter #{i}: #{html.inspect}"
      end
    end
  end

  describe ".agent_pages_render_slim_html_document" do
    let(:legacy_render_doc) do
      lambda do |payload|
        locale, title, canonical_url, description, preview, tags, author, pub_iso, pub_date,
          body_html, ad_fragment, target_paragraph, comments_html, footer_html = payload

        esc = ->(v) { ERB::Util.html_escape(v.to_s) }
        final_body = if ad_fragment && !ad_fragment.strip.empty?
                       if body_html.strip.empty? || target_paragraph <= 0
                         "#{ad_fragment}\n#{body_html}"
                       else
                         described_class.agent_pages_insert_html_ad(body_html, ad_fragment, target_paragraph)
                       end
                     else
                       body_html
                     end

        canonical_tag = if canonical_url && !canonical_url.strip.empty?
                          %(<link rel="canonical" href="#{esc.call(canonical_url)}">\n)
                        else
                          ""
                        end
        desc_tag = if description && !description.strip.empty?
                     %(<meta name="description" content="#{esc.call(description)}">\n)
                   else
                     ""
                   end
        robots_tag = preview ? %(<meta name="robots" content="noindex, nofollow">\n) : ""
        tags_tag = tags.any? ? %(<meta name="keywords" content="#{esc.call(tags.join(', '))}">\n) : ""

        meta_items = []
        meta_items << "By #{esc.call(author)}" if author && !author.strip.empty?
        if pub_iso && !pub_iso.strip.empty?
          meta_items << %(<time datetime="#{esc.call(pub_iso)}">#{esc.call(pub_date)}</time>)
        end
        meta_items << "Tags: #{esc.call(tags.map { |t| "##{t}" }.join(', '))}" if tags.any?
        meta_html = meta_items.empty? ? "" : "<p>#{meta_items.join(' · ')}</p>\n"

        comments_sec = if comments_html.strip.empty?
                         ""
                       else
                         "<section aria-label=\"Discussion\">\n#{comments_html}\n</section>\n"
                       end
        footer_sec = footer_html.strip.empty? ? "" : "<footer>\n#{footer_html}\n</footer>\n"

        <<~HTML
          <!DOCTYPE html>
          <html lang="#{esc.call(locale)}">
          <head>
          <meta charset="utf-8">
          <title>#{esc.call(title)}</title>
          #{canonical_tag}#{desc_tag}#{robots_tag}#{tags_tag}</head>
          <body>
          <main>
          <article>
          <header>
          <h1>#{esc.call(title)}</h1>
          #{meta_html}</header>
          #{final_body}
          </article>
          #{comments_sec}#{footer_sec}</main>
          </body>
          </html>
        HTML
      end
    end

    it "matches legacy SlimHtmlRenderer document assembly across 1,000 randomized documents" do
      rng = Random.new(424_268)
      locales = ["en", "fr", "pt-BR", "en&x"]
      titles = ["Simple Title", "A & B <Test> \"Quoted\" O'Reilly", "Unicode 🚀 日本語"]
      urls = [nil, "", "https://dev.to/author/post?a=1&b=2"]
      descs = [nil, "   ", "Short description with <tags> & \"quotes\""]
      tag_sets = [[], %w[ruby], %w[rust web a&b]]
      authors = [nil, "", "Ada O'Lovelace & Friends"]
      pubs = [[nil, nil], ["2026-05-01T12:00:00Z", "2026-05-01"]]
      bodies = ["", "<p>Only one.</p>", "<p>First.</p>\n<p>Second.</p>\n<p>Third.</p>"]
      ads = [nil, "", "<aside data-forem-agent-ad=\"true\">\n<p>Sponsor</p>\n</aside>"]
      comments = ["", "<p>Great post!</p>"]
      footers = ["", "<p>Footer link</p>"]

      1_000.times do |i|
        pub_iso, pub_date = pubs.sample(random: rng)
        payload = [
          locales.sample(random: rng),
          titles.sample(random: rng),
          urls.sample(random: rng),
          descs.sample(random: rng),
          rng.rand(2).zero?,
          tag_sets.sample(random: rng),
          authors.sample(random: rng),
          pub_iso,
          pub_date,
          bodies.sample(random: rng),
          ads.sample(random: rng),
          rng.rand(0..4),
          comments.sample(random: rng),
          footers.sample(random: rng),
        ]

        expected = legacy_render_doc.call(payload)
        actual = described_class.agent_pages_render_slim_html_document(payload)
        expect(actual).to eq(expected), "agent_pages_render_slim_html_document mismatch on iter #{i}"
      end
    end
  end

  describe ".embed_html_clean_raw_string" do
    it "strips NUL bytes and leading UTF-8 BOM, returning the same object when already clean", :aggregate_failures do
      clean = "<p>Hello 🚀</p>"
      result = described_class.embed_html_clean_raw_string(clean)
      expect(result).to eq(clean)
      expect(result.object_id).to eq(clean.object_id)

      dirty = "\uFEFF<p>He\x00llo</p>\uFEFF"
      expect(described_class.embed_html_clean_raw_string(dirty)).to eq("<p>Hello</p>\uFEFF")
      expect(described_class.embed_html_clean_raw_string(nil)).to be_nil
      expect(described_class.embed_html_clean_raw_string(+"abc".b)).to be_nil
    end

    it "matches Ruby cleanup across 1,000 randomized UTF-8 strings" do
      rng = Random.new(424_272)
      fragments = ["\uFEFF", "\x00", " ", "<p>世界</p>", "🚀", ""]
      1_000.times do
        raw = Array.new(rng.rand(0..12)) { fragments.sample(random: rng) }.join
        expect(described_class.embed_html_clean_raw_string(raw)).to eq(raw.delete("\x00").delete_prefix("\uFEFF"))
      end
    end

    it "defers bytes that do not match their declared encoding" do
      raw = (+"<p>café</p>").force_encoding(Encoding::US_ASCII)
      expect(described_class.embed_html_clean_raw_string(raw)).to be_nil
    end

    it "preserves US-ASCII when the cleaned string changes" do
      raw = "a\0b".encode(Encoding::US_ASCII)
      expect(described_class.embed_html_clean_raw_string(raw).encoding).to eq(Encoding::US_ASCII)
    end
  end

  describe ".embed_html_validate_complexity" do
    let(:legacy_validate_complexity) do
      lambda do |raw_html, max_depth:, max_nodes:|
        cleaned = raw_html.to_s.delete("\x00").delete_prefix("\uFEFF")
        doc = begin
          Nokogiri::HTML5.parse(cleaned, max_tree_depth: max_depth, max_errors: -1)
        rescue ArgumentError
          nil
        end
        return :too_deep if doc.nil?
        return :too_many_nodes if doc.xpath("count(//*)").to_i > max_nodes

        :ok
      end
    end

    it "handles edge cases, complexity limits, and defers to nil on ambiguous HTML5", :aggregate_failures do
      expect(described_class.embed_html_validate_complexity("", max_depth: 256, max_nodes: 15_000)).to eq(:ok)
      deep = "#{'<div>' * 255}deep#{'</div>' * 255}"
      expect(described_class.embed_html_validate_complexity(deep, max_depth: 256, max_nodes: 15_000))
        .to eq(:too_deep)
      ok_depth = "#{'<div>' * 254}ok#{'</div>' * 254}"
      expect(described_class.embed_html_validate_complexity(ok_depth, max_depth: 256, max_nodes: 15_000))
        .to eq(:ok)
      void_at_limit = "#{'<div>' * 254}<img>#{'</div>' * 254}"
      expect(described_class.embed_html_validate_complexity(void_at_limit, max_depth: 256, max_nodes: 15_000))
        .to eq(legacy_validate_complexity.call(void_at_limit, max_depth: 256, max_nodes: 15_000))
      many = "<div><span>1</span><span>2</span><span>3</span></div>"
      expect(described_class.embed_html_validate_complexity(many, max_depth: 256, max_nodes: 5))
        .to eq(:too_many_nodes)

      # Out-of-domain HTML5 constructs defer cleanly to Nokogiri::HTML5
      expect(described_class.embed_html_validate_complexity("<div><p>unclosed", max_depth: 256, max_nodes: 15_000))
        .to be_nil
      expect(described_class.embed_html_validate_complexity("<table><tr><td>x</td></tr></table>",
                                                            max_depth: 256, max_nodes: 15_000)).to be_nil
      expect(described_class.embed_html_validate_complexity("<svg><circle/></svg>", max_depth: 256, max_nodes: 15_000))
        .to be_nil
      expect(described_class.embed_html_validate_complexity("<p><span><p>x</p></span></p>",
                                                            max_depth: 256, max_nodes: 15_000)).to be_nil
    end

    it "defers bytes that do not match their declared encoding" do
      html = (+"<p>café</p>").force_encoding(Encoding::US_ASCII)
      expect(described_class.embed_html_validate_complexity(html, max_depth: 256, max_nodes: 15_000)).to be_nil
    end

    it "defers depth and node limits outside the signed 64-bit range", :aggregate_failures do
      html = "<p>Embed</p>"
      expect(described_class.embed_html_validate_complexity(html, max_depth: 2**63, max_nodes: 5)).to be_nil
      expect(described_class.embed_html_validate_complexity(html, max_depth: 256, max_nodes: 2**63)).to be_nil
    end

    it "matches Nokogiri::HTML5 complexity validation across 1,000 randomized documents" do
      rng = Random.new(424_270)
      tags = %w[div section article p span header footer main a strong em]
      voids = ["<br>", "<hr>", '<img src="a.png">', '<input type="text">']

      1_000.times do |i|
        parts = []
        depth = rng.rand(0..8)
        opened = []
        depth.times do
          t = tags.sample(random: rng)
          t = "span" if opened.include?("p") && %w[div section article p header footer main].include?(t)
          t = "span" if opened.include?("a") && t == "a"
          parts << "<#{t}>"
          opened << t
        end
        rng.rand(0..5).times do
          v = voids.sample(random: rng)
          v = "<br>" if opened.include?("p") && v == "<hr>"
          parts << (rng.rand(2).zero? ? v : "text #{i}")
        end
        opened.reverse_each { |t| parts << "</#{t}>" }
        html = parts.join

        max_depth = rng.rand(4..14)
        max_nodes = rng.rand(4..20)
        actual = described_class.embed_html_validate_complexity(html, max_depth: max_depth, max_nodes: max_nodes)
        expected = legacy_validate_complexity.call(html, max_depth: max_depth, max_nodes: max_nodes)
        expect(actual).to eq(expected), "validate_complexity mismatch on iter #{i}: html=#{html.inspect}"
      end
    end
  end

  describe ".embed_html_sanitize_and_wrap" do
    let(:dangerous_elements) { %w[base iframe frame frameset portal object embed applet] }
    let(:dangerous_meta_http_equiv) do
      %w[refresh set-cookie content-security-policy x-frame-options location window-target]
    end
    let(:disallowed_meta_names) { %w[referrer viewport] }
    let(:disallowed_form_targets) { %w[_top _parent] }
    let(:disallowed_link_rels) { %w[dns-prefetch preconnect prefetch prerender] }
    let(:unsafe_uri_re) { /\A[\x00-\x20]*(?:javascript|vbscript|data|file):/i }
    let(:allowed_link_schemes) { %w[http https mailto] }

    let(:legacy_sanitize_and_wrap) do
      lambda do |raw_html, csp_content:, base_css:, guard_bootstrap_js:, max_depth:, max_nodes:|
        cleaned = raw_html.to_s.delete("\x00").delete_prefix("\uFEFF")
        source_doc = begin
          Nokogiri::HTML5.parse(cleaned, max_tree_depth: max_depth, max_errors: -1)
        rescue ArgumentError
          nil
        end
        return :too_complex if source_doc.nil?
        return :too_complex if source_doc.xpath("count(//*)").to_i > max_nodes

        source_doc.css(dangerous_elements.join(", ")).each(&:remove)
        source_doc.css("meta").each do |meta|
          equiv = meta["http-equiv"].to_s.strip.downcase
          name = meta["name"].to_s.strip.downcase
          meta.remove if dangerous_meta_http_equiv.include?(equiv) ||
            disallowed_meta_names.include?(name) || meta.key?("charset")
        end
        source_doc.css("link").each do |link|
          rels = link["rel"].to_s.downcase.split(/\s+/)
          if (rels & disallowed_link_rels).any? || link["href"].to_s.match?(unsafe_uri_re)
            link.remove
          end
        end
        source_doc.css("[autofocus]").each { |n| n.remove_attribute("autofocus") }
        source_doc.css("a[ping], area[ping]").each { |n| n.remove_attribute("ping") }
        source_doc.css("button[formaction], input[formaction]").each { |n| n.remove_attribute("formaction") }
        source_doc.css("form").each do |form|
          form.remove_attribute("action") if form["action"].to_s.match?(unsafe_uri_re)
          form.remove_attribute("target") if disallowed_form_targets.include?(form["target"].to_s.strip.downcase)
        end
        source_doc.css("a[href], area[href]").each do |link|
          href = link["href"].to_s.strip
          next if href.blank? || href.start_with?("#")

          normalized = href.gsub(/[\x00-\x20]+/, "").downcase
          scheme_match = /\A([a-z][a-z0-9+.\-]*):/.match(normalized)
          unsafe_explicit = scheme_match && allowed_link_schemes.exclude?(scheme_match[1])
          if normalized.match?(unsafe_uri_re) || unsafe_explicit
            link.remove_attribute("href")
            next
          end

          link["target"] = "_blank"
          existing_rel = link["rel"].to_s.split(/\s+/).compact_blank
          link["rel"] = (existing_rel | %w[noopener noreferrer]).join(" ")
        end
        source_doc.css("img").each do |img|
          img["loading"] = "lazy" if img["loading"].blank?
          img["decoding"] = "async" if img["decoding"].blank?
        end
        source_doc.css("audio[autoplay], video[autoplay]").each { |m| m.remove_attribute("autoplay") }

        out_doc = Nokogiri::HTML5::Document.new
        html_node = out_doc.create_element("html")
        source_doc.at_css("html")&.attribute_nodes&.each do |attr|
          lname = attr.name.downcase
          next if lname.start_with?("data-forem-") || lname == "autofocus"

          html_node[attr.name] = attr.value
        end
        html_node["data-forem-embed"] = "1"
        html_node["data-forem-theme"] = "light"
        out_doc.add_child(html_node)

        head_node = out_doc.create_element("head")
        html_node.add_child(head_node)
        head_node.add_child(out_doc.create_element("meta", charset: "utf-8"))
        head_node.add_child(out_doc.create_element("meta", name: "viewport",
                                                           content: "width=device-width, initial-scale=1"))
        head_node.add_child(out_doc.create_element("meta", "name" => "referrer", "content" => "no-referrer",
                                                           "data-forem-wrapper-meta" => "1"))
        head_node.add_child(out_doc.create_element("meta", "http-equiv" => "Content-Security-Policy",
                                                           "content" => csp_content,
                                                           "data-forem-wrapper-meta" => "1"))
        style = out_doc.create_element("style", "data-forem-wrapper-style" => "1")
        style.content = base_css
        head_node.add_child(style)
        script = out_doc.create_element("script", "data-forem-wrapper-script" => "1")
        script.content = guard_bootstrap_js
        head_node.add_child(script)
        source_doc.at_css("head")&.children&.each { |c| head_node.add_child(c.dup) }

        body_node = out_doc.create_element("body")
        source_body = source_doc.at_css("body")
        source_body&.attribute_nodes&.each do |attr|
          lname = attr.name.downcase
          next if lname.start_with?("data-forem-") || lname == "autofocus"

          body_node[attr.name] = attr.value
        end
        source_body&.children&.each { |c| body_node.add_child(c.dup) }
        html_node.add_child(body_node)

        html_output = out_doc.to_html
        html_output.start_with?("<!DOCTYPE html>") ? html_output : "<!DOCTYPE html>#{html_output}"
      end
    end

    it "matches the wrapper for Unicode whitespace in HTML attributes", :aggregate_failures do
      html = <<~HTML
        <meta name="\u00A0viewport">
        <meta http-equiv="\u3000refresh">
        <link rel="author\u00A0preconnect" href="https://example.com">
        <a href="\u00A0#top" rel="author\u00A0next \u3000">Top</a>
        <form target="\u3000_parent"><button>Submit</button></form>
        <img loading="\u00A0" decoding="\u3000" src="icon.png">
      HTML
      wrapper = Pages::EmbedHtmlWrapper.new(html, blocked_hosts: [], local_http: false)

      actual = described_class.embed_html_sanitize_and_wrap(
        html,
        csp_content: Pages::EmbedHtmlWrapper.meta_csp_content(local_http: false),
        base_css: Pages::EmbedHtmlWrapper::BASE_WRAPPER_CSS,
        guard_bootstrap_js: wrapper.__send__(:build_guard_bootstrap_js),
        max_depth: 256,
        max_nodes: 15_000,
      )

      expect(actual).to eq(wrapper.__send__(:legacy_call))
      expect(Nokogiri::HTML5.parse(actual).at_css("a")["target"]).to eq("_blank")
    end

    it "matches Nokogiri serialization of leading newlines in pre and textarea" do
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }

      %w[pre textarea].product(["\n", "\n\n", "\r\n\r\n"]).each do |tag, newlines|
        html = "<#{tag}>#{newlines}line</#{tag}>"
        expect(described_class.embed_html_sanitize_and_wrap(html, **opts))
          .to eq(legacy_sanitize_and_wrap.call(html, **opts))
      end
    end

    it "defers content and wrapper options that do not match their declared encoding", :aggregate_failures do
      invalid = (+"<p>café</p>").force_encoding(Encoding::US_ASCII)
      html = "<p>Embed</p>"
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }

      expect(described_class.embed_html_sanitize_and_wrap(invalid, **opts)).to be_nil
      %i[csp_content base_css guard_bootstrap_js].each do |option|
        expect(described_class.embed_html_sanitize_and_wrap(html, **opts.merge(option => invalid))).to be_nil
      end
    end

    it "keeps implicit head whitespace when an explicit body follows" do
      html = "<style>p { color: blue }</style> \n<body>hello</body>"
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }

      expect(described_class.embed_html_sanitize_and_wrap(html, **opts))
        .to eq(legacy_sanitize_and_wrap.call(html, **opts))
    end

    it "consumes the same leading BOMs as the wrapper's Nokogiri parser" do
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }

      (1..3).each do |bom_count|
        html = "#{"\uFEFF" * bom_count}<title>Widget</title><p>Embed</p>"
        expect(described_class.embed_html_sanitize_and_wrap(html, **opts))
          .to eq(legacy_sanitize_and_wrap.call(html, **opts))
      end
    end

    it "preserves order while removing duplicates from long rel attributes" do
      rel = (0...30_000).map { |i| i.to_s(36) }.join(" ")
      html = %(<a href="/workshops" rel="#{rel} 0 noopener 1">Workshops</a>)
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }

      expect(described_class.embed_html_sanitize_and_wrap(html, **opts))
        .to eq(legacy_sanitize_and_wrap.call(html, **opts))
    end

    it "defers depth and node limits outside the signed 64-bit range", :aggregate_failures do
      html = "<p>Embed</p>"
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }
      expect(described_class.embed_html_sanitize_and_wrap(html, **opts.merge(max_depth: 2**63))).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap(html, **opts.merge(max_nodes: 2**63))).to be_nil
    end

    it "defers to nil on out-of-domain HTML5 inputs (entities in href, unclosed tags, svg, tables)",
       :aggregate_failures do
      opts = { csp_content: "default-src 'none'", base_css: "body{}", guard_bootstrap_js: "init();",
               max_depth: 256, max_nodes: 15_000 }
      expect(described_class.embed_html_sanitize_and_wrap('<a href="&#106;avascript:alert(1)">x</a>', **opts))
        .to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<div><p>unclosed", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<svg><rect/></svg>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<table><tr><td>a</td></tr></table>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap('<a href="a" href="b">dup</a>', **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<ul><li>1<li>2</ul>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<form><form></form></form>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap('<div><!--><img src="x"><!-- --></div>', **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<div><frame><p>Keep</p></frame></div>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<textarea>Draft</textarea/><p>Keep</p></textarea>", **opts))
        .to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("#{'<h1>' * 255}x#{'</h1>' * 255}", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("#{'<button>' * 255}x#{'</button>' * 255}", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<p><center>x</center></p>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap('<p>a</p><head><img src="x"></head>', **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<head><div>hi</div></head>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<head>hello</head>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<head></head><style>p{}</style><p>x</p>", **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<p>a<br_x>b</p>", **opts)).to be_nil
      expect(
        described_class.embed_html_sanitize_and_wrap(
          '<p><image src="https://cdn.example.test/x.png"></image></p>', **opts
        ),
      ).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap('<bgsound src="a.mid"><p>x</p>', **opts)).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap('<basefont size="3"><p>x</p>', **opts)).to be_nil

      [
        "  hello",
        "<meta name=\"description\" content=\"x\">\n hello",
        "<head></head> hello",
        "<head></head>  \n<p>x</p>",
        "<head></head><p>x</p><style>p{}</style>",
      ].each do |ws_html|
        expect(described_class.embed_html_sanitize_and_wrap(ws_html, **opts))
          .to eq(legacy_sanitize_and_wrap.call(ws_html, **opts))
      end

      attrs_400 = (0...400).map { |i| "data-a#{i}=\"1\"" }.join(" ")
      attrs_401 = (0...401).map { |i| "data-a#{i}=\"1\"" }.join(" ")
      expect(
        described_class.embed_html_validate_complexity("<div #{attrs_400}>ok</div>", max_depth: 256, max_nodes: 15_000),
      ).to eq(:ok)
      expect(described_class.embed_html_sanitize_and_wrap("<div #{attrs_400}>ok</div>", **opts)).to be_a(String)
      expect(
        described_class.embed_html_validate_complexity("<div #{attrs_401}>no</div>", max_depth: 256, max_nodes: 15_000),
      ).to be_nil
      expect(described_class.embed_html_sanitize_and_wrap("<div #{attrs_401}>no</div>", **opts)).to be_nil
    end

    it "matches Nokogiri::HTML5 Pages::EmbedHtmlWrapper output byte-for-byte across 1,000 randomized documents" do
      rng = Random.new(424_271)
      csp = "default-src 'none'; script-src 'unsafe-inline' https:; style-src 'unsafe-inline' https:"
      css = ":where(body) { margin: 0; }"
      js = '(() => { initEmbedInnerGuard({"blockedHosts":["dev.to"],"allowLocalHttp":false}); })();'

      head_snippets = [
        "<title>Widget &amp; Demo</title>",
        "<style>body > p { color: navy; }</style>",
        '<meta charset="utf-8">',
        '<meta http-equiv="refresh" content="0;url=https://evil.test/">',
        '<meta name="referrer" content="unsafe-url">',
        '<meta name="description" content="Safe desc">',
        '<link rel="dns-prefetch" href="https://tracker.test">',
        '<link rel="stylesheet" href="https://cdn.example.test/style.css">',
        '<link rel="stylesheet" href="javascript:alert(1)">',
        '<base href="https://evil.test/">',
      ]

      body_snippets = [
        '<div id="demo" class="box">Hello &amp; welcome 🚀</div>',
        '<p>Content with &lt;tags&gt; and "quotes" &amp; 日本語</p>',
        '<a id="safe" href="https://example.com" target="_top" ping="https://track.test">Safe</a>',
        '<a href="https://example.com/2" rel="external noopener">Rel</a>',
        '<a href="mailto:hi@example.com">Mail</a>',
        '<a href="javascript:alert(1)">JS</a>',
        '<a href="ftp://files.example.com">FTP</a>',
        '<a href="#section-2">Jump</a>',
        '<a href="   ">Blank</a>',
        "<a href=\"\u00A0\">Unicode blank href</a>",
        "<a href=\"/workshops\" rel=\"author \u00A0 next\">Unicode blank rel token</a>",
        "<img src=\"icon.png\" loading=\"\u00A0\" decoding=\"\u3000\">",
        '<form action="javascript:alert(1)" target="_top"><input autofocus><button formaction="https://evil.test">Go</button></form>',
        '<form action="https://example.com/submit" target="_self"><input type="text"></form>',
        '<img src="https://cdn.example.test/pic.png">',
        '<img src="https://cdn.example.test/pic2.png" loading="eager" decoding="sync">',
        '<img src="https://cdn.example.test/pic3.png" loading="  " decoding="">',
        '<audio autoplay src="https://cdn.example.test/sound.mp3"></audio>',
        '<video autoplay controls src="https://cdn.example.test/v.mp4"></video>',
        '<iframe srcdoc="<script>alert(1)</script>"></iframe>',
        '<object data="https://evil.test/x.swf"><p>fallback</p></object>',
        '<embed src="https://evil.test/x.swf">',
        "<script>const ok = 1 < 2 && true;</script>",
        "<pre>\nline1\nline2\n</pre>",
        "<textarea>\nhello\n</textarea>",
      ]

      1_000.times do |i|
        full_doc = rng.rand(2).zero?
        chosen_head = Array.new(rng.rand(0..4)) { head_snippets.sample(random: rng) }.join("\n  ")
        chosen_body = Array.new(rng.rand(1..6)) { body_snippets.sample(random: rng) }.join("\n  ")

        html = if full_doc
                 html_attr = rng.rand(2).zero? ? ' lang="fr" data-forem-spoof="1" autofocus' : ""
                 body_attr = rng.rand(2).zero? ? ' class="custom" data-widget="yes" data-forem-x="bad"' : ""
                 "<!DOCTYPE html>\n<html#{html_attr}>\n  <head>\n  #{chosen_head}\n  </head>\n  " \
                   "<body#{body_attr}>\n  #{chosen_body}\n  </body>\n</html>\n"
               else
                 prefix = rng.rand(3).zero? ? "\uFEFF" : ""
                 "#{prefix}#{chosen_head}\n#{chosen_body}"
               end

        max_nodes = rng.rand(10).zero? ? 6 : 15_000
        actual = described_class.embed_html_sanitize_and_wrap(
          html,
          csp_content: csp,
          base_css: css,
          guard_bootstrap_js: js,
          max_depth: 256,
          max_nodes: max_nodes,
        )
        expected = legacy_sanitize_and_wrap.call(
          html,
          csp_content: csp,
          base_css: css,
          guard_bootstrap_js: js,
          max_depth: 256,
          max_nodes: max_nodes,
        )
        expect(actual).to eq(expected), "embed_html_sanitize_and_wrap mismatch on iter #{i}:\nHTML:\n#{html}"
      end
    end
  end

  describe ".agent_pages_html_to_markdown & .agent_pages_extract_html_fallback" do
    before do
      require "nokogiri"
      require "reverse_markdown"
      require_relative "../../app/lib/reverse_markdown/converters/custom_pre"
      require_relative "../../app/lib/reverse_markdown/converters/custom_text"
    end

    let(:strip_selectors) do
      [
        "script", "style", "noscript", "template", "svg", "nav", "aside", "form", "button",
        "header.crayons-header", "footer.crayons-footer", ".highlight__panel", ".js-actions-panel",
        ".js-bb-c", ".js-billboard-container", ".crayons-bb", "[data-display-unit]",
        "[aria-hidden='true']", ".skip-content-link", ".screen-reader-only",
        ".crayons-modal", ".crayons-dropdown"
      ].join(", ")
    end

    let(:main_content_selectors) { %w[main #main-content article #page-content body] }

    let(:legacy_tidy_markdown) do
      lambda do |markdown|
        markdown
          .to_s
          .gsub("\r\n", "\n")
          .tr("\u00A0", " ")
          .gsub(/^[ \t]+$/, "")
          .gsub(/([ \t]+)\n/) { Regexp.last_match(1).end_with?("  ") ? "  \n" : "\n" }
          .gsub(/\n{3,}/, "\n\n")
          .strip
      end
    end

    let(:legacy_from_html) do
      lambda do |html, prefer_main_content: false|
        return "" if html.nil? || html.strip.empty?

        doc = Nokogiri::HTML(html.to_s)
        root = if prefer_main_content
                 main_content_selectors.lazy.filter_map { |sel| doc.at_css(sel) }.first || doc.root
               else
                 doc.at_css("body") || doc.root
               end
        return "" unless root

        root.css(strip_selectors).remove
        root.css("iframe").each do |iframe|
          src = iframe["src"].to_s.strip
          if src.start_with?("http://", "https://")
            link = Nokogiri::XML::Node.new("p", root.document)
            anchor = Nokogiri::XML::Node.new("a", root.document)
            anchor["href"] = src
            anchor.content = src
            link.add_child(anchor)
            iframe.replace(link)
          else
            iframe.remove
          end
        end
        root.css("a.anchor").remove

        markdown = ReverseMarkdown.config.with(github_flavored: true, unknown_tags: :bypass) do
          result = ReverseMarkdown::Converters.lookup(root.name).convert(root)
          ReverseMarkdown.cleaner.tidy(result)
        end
        legacy_tidy_markdown.call(markdown)
      end
    end

    let(:legacy_extract_metadata) do
      lambda do |html|
        return [nil, nil, nil] if html.nil? || html.blank?

        doc = Nokogiri::HTML(html.to_s)
        title = doc.at_css("title")&.text&.strip.presence
        description = doc.at_css("meta[name='description']")&.[]("content")&.strip.presence
        canonical = doc.at_css("link[rel='canonical']")&.[]("href")&.strip.presence
        [title, description, canonical]
      end
    end

    let(:legacy_extract_fallback) do
      lambda do |html|
        return [nil, nil, nil, ""] if html.nil? || html.blank?

        title, description, canonical = legacy_extract_metadata.call(html)
        body_markdown = legacy_from_html.call(html, prefer_main_content: true)
        [title, description, canonical, body_markdown]
      end
    end

    it "extracts metadata, strips chrome, rewrites iframes, and matches legacy Nokogiri + ReverseMarkdown" do
      html = <<~HTML
        <!DOCTYPE html>
        <html>
          <head>
            <title>  Hello &amp; Welcome 🚀 </title>
            <meta name="description" content="  A &mdash; great summary  ">
            <link rel="canonical" href=" https://dev.to/hello ">
          </head>
          <body>
            <header class="crayons-header"><nav>Site Nav</nav></header>
            <main>
              <h1><a class="anchor" href="#top">#</a>Welcome</h1>
              <p>Intro with <strong>bold</strong>, <em>italic</em>, <del>old</del>, and <code>inline_code</code>.</p>
              <div class="highlight-ruby"><pre><code>puts "hello_world"</code></pre></div>
              <div data-display-unit="true">Ad chrome</div>
              <svg viewBox="0 0 24 24"><path d="M0 0"/></svg>
              <iframe src="https://example.com/embed_1">fallback</iframe>
              <iframe src="javascript:alert(1)">bad</iframe>
              <blockquote><p>Quoted line one</p><p>Quoted line two</p></blockquote>
              <ul><li><p>First</p></li><li>Second</li></ul>
              <table><thead><tr><th>Col 1</th><th>Col 2</th></tr></thead><tbody><tr><td>A</td><td>B</td></tr></tbody></table>
            </main>
            <footer class="crayons-footer">Footer</footer>
          </body>
        </html>
      HTML

      expect(described_class.agent_pages_extract_html_metadata(html)).to eq(
        ["Hello & Welcome 🚀", "A — great summary", "https://dev.to/hello"],
      )
      expect(described_class.agent_pages_html_to_markdown(html, prefer_main_content: true)).to eq(
        legacy_from_html.call(html, prefer_main_content: true),
      )
      expect(described_class.agent_pages_extract_html_fallback(html)).to eq(
        legacy_extract_fallback.call(html),
      )
    end

    it "handles nil, empty, whitespace-only, and punctuation-only boundary inputs" do
      expect([
               described_class.agent_pages_html_to_markdown(nil),
               described_class.agent_pages_extract_html_metadata(nil),
               described_class.agent_pages_extract_html_fallback(nil),
             ]).to eq([nil, nil, nil])

      ["", "   \n\t  ", "\u00A0"].each do |blank_input|
        expect(described_class.agent_pages_html_to_markdown(blank_input)).to eq("")
        expect(described_class.agent_pages_extract_html_metadata(blank_input)).to eq([nil, nil, nil])
        expect(described_class.agent_pages_extract_html_fallback(blank_input)).to eq([nil, nil, nil, ""])
      end

      ["...", "---", "!@#$%"].each do |punct|
        expect(described_class.agent_pages_html_to_markdown(punct)).to eq(legacy_from_html.call(punct))
        expect(described_class.agent_pages_extract_html_metadata(punct)).to eq(legacy_extract_metadata.call(punct))
        expect(described_class.agent_pages_extract_html_fallback(punct)).to eq(legacy_extract_fallback.call(punct))
      end
    end

    it "preserves parity on comments, valueless attributes, brush fences, scripts, and single-run delimiters" do
      cases = [
        ["<p>one<!--note-->\ntwo</p>", false],
        ['<details open id="faq"><summary>FAQ</summary></details>', false],
        ['<pre class="brush: ruby; gutter: false;">puts 1</pre>', false],
        ["<pre class=\"brush: none\nbrush: ruby;\">puts 1</pre>", false],
        ["<pre class=\"brush: ;\nbrush: ruby;\">puts 1</pre>", false],
        ["<p>x~~~~y</p>", false],
        ["<p>A&#65;&#x42;C</p>", false],
        ["<p>A\uFEFFB</p>", false],
        ["<body><template><!-- </template><p>Internal</p><template> --></template><p>Visible</p></body>", false],
        ["<body><iframe><!-- </iframe><p>Leak</p><iframe> --></iframe><p>Ok</p></body>", false],
        ['<script>x!</script><main><img src="/i"><a href="/x">X</a></main>', true],
        ['<p>Hi!</p><script>x</script><main><img src="/i"><a href="/x">X</a></main>', true],
        [
          "<html><head><title>Real Title</title></head>" \
          "<body><svg><title>Icon</title></svg><main><p>Hi</p></main></body></html>",
          true,
        ],
      ]
      cases.each do |html, prefer_main|
        actual = described_class.agent_pages_html_to_markdown(html, prefer_main_content: prefer_main)
        expect(actual).not_to be_nil, "expected fast-path hit for #{html.inspect}"
        expect(actual).to eq(legacy_from_html.call(html, prefer_main_content: prefer_main))
      end
    end

    it "returns nil for out-of-domain HTML inputs so callers transparently fall back to legacy Nokogiri" do
      md_defer_cases = [
        ["<p>Unclosed", false],
        ["<p>Block <div>inside</div></p>", false],
        ["<p>Unknown &unknownentity; here</p>", false],
        ["<p>Invalid &#1; and &#xFFFF;</p>", false],
        ["<p>Control\x01byte</p>", false],
        ["<p>Vertical\x0Btab</p>", false],
        ["<p>Form\x0Cfeed</p>", false],
        ["<p>Nonchar\uFFFEB</p>", false],
        ["\uFEFF<p>Help</p>", false],
        ["\uFEFF", false],
        ["<html><p>Intro</p><body><p>Details</p></body></html>", false],
        ["<p>Intro</p><body><p>Details</p></body>", false],
        ["<html><body><p>A</p></body><p>B</p></html>", false],
        ["<div><head><title>Bad</title></head><p>Ok</p></div>", false],
        ["<html><head><p>Oops</p><title>T</title></head><body><p>B</p></body></html>", false],
        ["<html><head>Loose<title>T</title></head><body><p>B</p></body></html>", false],
        ["Overview<div>Details</div>", false],
        ["<p>A<!-- note --!>B<!-- end -->C</p>", false],
        ["<p>a<!-->b<!--c-->d</p>", false],
        ["<p>a<!--->b<!--c-->d</p>", false],
        ["<body><hr.note><p>Text</p></body>", false],
        ["<main><form>Outer<form>Inner</form>Keep</form></main>", true],
        ['<p><a href="/1">One<a href="/2">Two</a></a></p>', false],
        ["<b><p>Hi</p></b>", false],
        ["<h1>A<p>B</p></h1>", false],
        ["<ol><form>X</form><li>A</li></ol>", false],
        ["<dl><dt>A<dd>B</dd></dt></dl>", false],
        ['<video><source src="a.mp4" aria-hidden="true"><p>Fallback</p></video>', false],
        ['<p>Hello<wbr aria-hidden="true">World</p>', false],
        ['<svg><g id="main-content"><text>Map</text></g></svg><article>Body</article>', true],
        ['<template><div id="main&#45;content">T</div></template><article>Body</article>', true],
        ['<iframe src="https://example.com"><main><p>F</p></main></iframe><article>Body</article>', true],
        ['<iframe id="main-content" src="https://example.com">Fallback copy</iframe><article>Page</article>', true],
        ['<template id="main-content"><p>Offline</p></template><article>Page</article>', true],
        ['<svg id="main-content"><text>Diagram</text></svg><article>Page</article>', true],
        ['<noscript id="page-content"><p>Enable JS</p></noscript><body><p>Body</p></body>', true],
        [
          '<p>Watch!</p><template><span>Unused</span></template><main><img src="/logo"><a href="/docs">Docs</a></main>',
          true,
        ],
        ["<div/>", false],
        ["<p>Null\x00byte</p>", false],
      ]
      md_defer_cases.each do |html, prefer_main|
        expect(described_class.agent_pages_html_to_markdown(html, prefer_main_content: prefer_main))
          .to be_nil, "expected deferral for #{html.inspect} (prefer_main=#{prefer_main})"
      end

      meta_defer_cases = [
        "<title>Outside head</title>",
        "<html><head><title>News<!--note--> Today</title></head><body></body></html>",
        "<body><template><title>Embedded title</title></template><main>Body</main></body>",
        "<html><body><svg><title>Icon</title></svg><p>Hi</p></body></html>",
      ]
      meta_defer_cases.each do |html|
        expect(described_class.agent_pages_extract_html_metadata(html))
          .to be_nil, "expected metadata deferral for #{html.inspect}"
      end

      template_meta_html = "<body><template><title>Embedded title</title></template><main>Body</main></body>"
      expect(described_class.agent_pages_extract_html_fallback(template_meta_html)).to be_nil
      expect(described_class.agent_pages_extract_html_fallback("binary \xFF".b)).to be_nil
    end

    it "matches legacy Nokogiri + ReverseMarkdown across 1,000 randomized HTML documents and fragments" do
      rng = Random.new(424_242)

      head_snippets = [
        "<title>  Page Title &amp; More  </title>",
        "<title>Emoji 🎉 &mdash; Café</title>",
        "<title>   </title>",
        '<meta name="description" content="  Concise &quot;desc&quot; here. ">',
        '<meta name="description" content="   ">',
        '<meta name="author" content="Jane">',
        '<link rel="canonical" href=" https://dev.to/post/123 ">',
        '<link rel="stylesheet" href="/app.css">',
      ]

      inline_snippets = [
        "Plain text with *stars* and _underscores_ and `code_span`.",
        "Text with &amp; &lt;tags&gt; &nbsp; and café 🚀.",
        "<strong>Bold text</strong> and <em>italic text</em>.",
        "<b>Nested <strong>strong</strong></b> and <i>nested <em>em</em></i>.",
        "<del>Removed</del> and <s>struck</s> text.",
        'Check <a href="https://example.com" title="My *Title*">this link</a>!',
        'Watch!<a href="https://example.com/bang">Bang link</a>',
        '<a href="">Empty href</a> and <a class="anchor" href="#sec">#</a>',
        '<img src="https://img.example.com/a.png" alt="Diagram" title="Fig 1"/>',
        "<code>foo_bar * 2</code>",
        "Line one<br/>Line two",
      ]

      block_snippets = [
        "<p>#{inline_snippets[0]} #{inline_snippets[2]}</p>",
        "<p>#{inline_snippets[1]} #{inline_snippets[5]}</p>",
        "<p>#{inline_snippets[6]} #{inline_snippets[7]}</p>",
        "<h2>Heading Two</h2>",
        "<h3><a class=\"anchor\" href=\"#h3\">#</a>Heading Three</h3>",
        "<div class=\"highlight-ruby\"><pre><code>def hi\n  puts 'ok'\nend</code></pre></div>",
        "<pre class=\"language-rust\"><code>fn main() {}</code></pre>",
        "<blockquote><p>First quote</p><p>Second quote</p></blockquote>",
        "<ul><li>Alpha</li><li>Beta</li></ul>",
        "<ol><li><p>One</p></li><li><p>Two</p></li></ol>",
        "<figure><img src=\"https://img.example.com/b.png\" alt=\"B\"><figcaption>Caption B</figcaption></figure>",
        "<table><thead><tr><th>K</th><th>V</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table>",
        "<hr>",
        '<iframe src="https://example.com/embed_x">fallback</iframe>',
        '<iframe src="data:text/html,bad">drop</iframe>',
        "<script>var x = 1;</script>",
        "<style>.a { color: red; }</style>",
        '<svg viewBox="0 0 10 10"><path d="M0 0"/></svg>',
        '<div data-display-unit="1"><p>Ad</p></div>',
        '<span aria-hidden="true">Hidden</span>',
        '<div class="crayons-bb">Billboard</div>',
        '<nav><a href="/">Home</a></nav>',
        "<aside><p>Sidebar</p></aside>",
        "<form><button>Submit</button></form>",
      ]

      root_wrappers = [
        ->(inner) { "<main>#{inner}</main>" },
        ->(inner) { "<div id=\"main-content\">#{inner}</div>" },
        ->(inner) { "<article>#{inner}</article>" },
        ->(inner) { "<div id=\"page-content\">#{inner}</div>" },
        ->(inner) { "<div>#{inner}</div>" },
      ]

      1_000.times do |i|
        prefer_main = rng.rand(2).zero?
        chosen_blocks = Array.new(rng.rand(1..5)) { block_snippets.sample(random: rng) }.join("\n")
        wrapped = root_wrappers.sample(random: rng).call(chosen_blocks)
        chosen_head = Array.new(rng.rand(0..4)) { head_snippets.sample(random: rng) }.join("\n")
        full_html = "<!DOCTYPE html><html><head>#{chosen_head}</head><body>" \
                    "<header class=\"crayons-header\">Top</header>#{wrapped}" \
                    "<footer class=\"crayons-footer\">Bottom</footer></body></html>"

        md_input = rng.rand(2).zero? ? full_html : wrapped
        actual_md = described_class.agent_pages_html_to_markdown(md_input, prefer_main_content: prefer_main)
        expected_md = legacy_from_html.call(md_input, prefer_main_content: prefer_main)
        expect(actual_md).not_to be_nil, "unexpected nil on iter #{i}:\n#{md_input}"
        expect(actual_md).to eq(expected_md),
                             "markdown mismatch (prefer_main=#{prefer_main}) on iter #{i}:\n#{md_input}"

        actual_meta = described_class.agent_pages_extract_html_metadata(full_html)
        expected_meta = legacy_extract_metadata.call(full_html)
        expect(actual_meta).to eq(expected_meta),
                               "agent_pages_extract_html_metadata mismatch on iter #{i}:\n#{full_html}"

        actual_fb = described_class.agent_pages_extract_html_fallback(full_html)
        expected_fb = legacy_extract_fallback.call(full_html)
        expect(actual_fb).to eq(expected_fb),
                             "agent_pages_extract_html_fallback mismatch on iter #{i}:\n#{full_html}"
      end
    end
  end

  describe "unified SSR engine (.ssr_render_*)" do
    include ForemSsrLegacyOracles

    let(:en_months) { %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec] }
    let(:tricky_strings) do
      [
        "",
        "   ",
        "Plain ASCII Title",
        "Rust & Ruby <script>alert(\"xss\")</script> 'quotes'",
        "Café 🚀 &mdash; naïve 100% + a/b?c=1&d=2#top",
        "José García — multibyte name & co.",
        "Line1\nLine2\r\nEnd </script> $`\\",
        "Title with ~tilde~ _under_ -dash- .dot. !bang*star'quote(paren)",
        "🚀" * 25,
        "A" * 115,
      ]
    end
    let(:plain_sidebar_strings) do
      [
        "",
        "   ",
        "Principal Engineer at Forem",
        "Rust & Ruby — Systems + Performance 🚀",
        "José García (San Francisco, CA)",
        "Line 1\nLine 2\n\nParagraph 2 with 'quotes' & \"double\"",
        "100% open-source builder",
      ]
    end
    let(:actions_static) do
      [
        "<svg id=\"hp\"/>", "<img id=\"hpa\"/>", "<svg id=\"cm\"/>",
        "<svg id=\"sv\"/>", "<svg id=\"sf\"/>", "<svg id=\"bs\"/>",
        "<svg id=\"ov\"/>", "<svg id=\"cp\"/>",
        "Add reaction", "Jump aria", "Jump label", "Save title",
        "Save aria", "Boost", "More", "Copy", "Copied!",
        "Share X", "Share LI", "Share FB", "Share Mastodon",
        "Share via", "Report"
      ]
    end
    let(:reaction_cats) do
      [
        "like", "Heart",
        "<img src=\"/h.svg\" width=\"32\" height=\"32\" />",
        "<img src=\"/h.svg\" width=\"24\" height=\"24\" />",
        "unicorn", "Unicorn",
        "<img src=\"/u.svg\" width=\"32\" height=\"32\" />",
        "<img src=\"/u.svg\" width=\"24\" height=\"24\" />"
      ]
    end

    it "validates input types and array lengths cleanly without raising", :aggregate_failures do
      expect(described_class.ssr_render_billboard([], [])).to be_nil
      expect(described_class.ssr_render_billboard("bad", [])).to be_nil
      expect(described_class.ssr_render_application_layout([], [])).to be_nil
      expect(described_class.ssr_render_article_page_meta([])).to be_nil
      expect(described_class.ssr_render_article_actions([], [], [])).to be_nil
      expect(described_class.ssr_render_article_sticky_nav_articles([], [])).to be_nil
      expect(described_class.ssr_render_article_show([], [], [], [], [], [], [], nil, [], [], [], [])).to be_nil
      expect(described_class.ssr_render_user_meta([])).to be_nil
      expect(described_class.ssr_render_user_profile_header([], [], [], [], [])).to be_nil
      expect(described_class.ssr_render_user_sidebar_additional([], -1, [], [], [])).to be_nil
      expect(described_class.ssr_render_user_sidebar_profile_details(["odd"])).to be_nil
      expect(described_class.ssr_render_user_sidebar_stats([])).to be_nil
      expect(described_class.ssr_render_user_profile_page([])).to be_nil
    end

    it "matches legacy_ssr_billboard exactly across 1,000 randomized billboards and edge cases" do
      rng = Random.new(202_612_01)
      placements = %w[
        sidebar_left feed_first home_hero post_fixed_bottom page_fixed_bottom
        post_body_bottom post_body_bottom_secondary external_feed
      ]
      templates = %w[authorship_box plain]
      types = %w[in_house community external]
      colors = [nil, "", "  ", "#3b49df", "#ff0055"]
      behaviors = [nil, "persistent", "dismissible"]
      bb_static = [
        "DEV & Co", "Promoted", "Menu", "What is a billboard?",
        "Manage prefs", "Edit", "Report",
        "<svg id=\"ov\"/>", "<svg id=\"in\"/>", "<svg id=\"st\"/>",
        "<svg id=\"ed\"/>", "<svg id=\"fl\"/>", "<svg id=\"x\"/>",
        "<svg id=\"ch\"/>", "initSurvey();"
      ]

      1_000.times do |i|
        area = placements[i % placements.size]
        embedded = area == "external_feed"
        template = templates.sample(random: rng)
        type_of = types.sample(random: rng)
        color = colors.sample(random: rng)
        behavior = behaviors.sample(random: rng)
        signed_in = rng.rand(2).zero?
        hidden = rng.rand(2).zero?
        has_survey = rng.rand(4).zero?
        long_body = rng.rand(2).zero?
        raw_body = if long_body
                     "<p>#{'🚀' * 760}#{has_survey ? '<div class="ltag-survey"></div>' : ''}</p>"
                   else
                     "<p>Short #{has_survey ? '<div class="ltag-survey"></div>' : ''}</p>"
                   end
        custom_label = rng.rand(3).zero? ? tricky_strings.sample(random: rng) : nil
        country = rng.rand(2).zero? ? "US" : nil
        anon = rng.rand(2).zero?
        dismissal = rng.rand(2).zero? ? "sku-#{i}" : nil
        min_html = behavior == "persistent" && rng.rand(2).zero? ? "<p>Mini</p>" : nil
        has_org = !embedded && template != "plain" && rng.rand(2).zero?
        bb_id = (i % 10).zero? ? nil : i + 1

        input = [
          bb_id, area, embedded, template, color, type_of, behavior, dismissal,
          rng.rand(2).zero? ? "desktop" : nil, custom_label,
          rng.rand(2).zero? ? 10 : nil, rng.rand(2).zero? ? 42 : nil,
          embedded ? "embed" : "home", hidden, country, anon, signed_in,
          has_org ? "/org" : nil, has_org ? "Org & Co" : nil, has_org ? "/org.png" : nil,
          raw_body, raw_body, min_html, min_html
        ]
        actual = described_class.ssr_render_billboard(bb_static, input)
        expected = legacy_ssr_billboard(bb_static, input)
        expect(actual).to eq(expected), "billboard mismatch on iter #{i}"
        expect(actual).to include('data-id=""') if bb_id.nil?
      end
    end

    it "matches legacy_ssr_application_layout exactly across 1,000 randomized documents" do
      rng = Random.new(202_612_02)
      controllers = %w[stories events comments podcast_episodes notifications articles_search]
      feed_types = ["", "discover", "following", "curated", "other"]
      hexes = ["#3b49df", "#123456", "bad-hex"]

      1_000.times do |i|
        comm = tricky_strings.sample(random: rng)
        internal_nav = rng.rand(2).zero?
        signed_in = rng.rand(2).zero?
        embedded = rng.rand(4).zero?
        bs_on = rng.rand(3).zero?
        hb_on = !bs_on && rng.rand(3).zero?
        custom_org_bg = rng.rand(4).zero? ? "#112233" : nil
        render_bottom = !internal_nav && rng.rand(3).zero?
        rr = rng.rand(2).zero? ? ["/like.svg", "Heart & Co", "like", "1"] : []

        accent_bg = [nil, "#ffffff", "#223344"].sample(random: rng)
        ctx = [
          comm, "dev.to", "test", rng.rand(2).zero?, "sans-serif", hexes.sample(random: rng),
          "79, 98, 255", "59, 73, 223", "47, 58, 178",
          accent_bg,
          rng.rand(2).zero? ? "<!--head-->" : "",
          rng.rand(2).zero? ? "<!--foot-->" : "",
          rng.rand(2).zero?, rng.rand(2).zero?, rng.rand(2).zero?,
          "APPID", "KEY&1", "bb", "G-123", "user", "platform", "2026-01-01", "abc123",
          bs_on, "https://dsn.example/1", rng.rand(2).zero? ? "prod" : "",
          hb_on, "hb-key", "fp123",
          "/min.css", "/views.css", "/crayons.css",
          "<script src=\"/base.js\"></script>", "<script src=\"/ev.js\"></script>",
          "<script src=\"/cp.js\"></script>", "<script src=\"/s.js\"></script>",
          "<script src=\"/rb.js\"></script>", "<script src=\"/si.js\"></script>",
          "/s.js", "/m.js", "/pe.js", "/ct.js", "/ep.js", "/wm.js",
          "/ps.js", "/mp.js", "/bs.js", "/hb.js", "/cp.js", "/es.js",
          "/pr.js", "/ac.js", "<link rel=\"icon\" href=\"/f.ico\">",
          "/180.png", "/152.png", "/167.png", "/192.png", "/128.png", "/512.png",
          "/sub.png", "/lead.svg", "/os.xml", "/llms.txt",
          rng.rand(2).zero? ? "/logo.png" : nil, rng.rand(2).zero? ? "10 / 8" : nil,
          rng.rand(4).zero? ? "2026-01-01T00:00:00" : nil,
          rng.rand(4).zero? ? "2026-01-02T00:00:00" : nil,
          "en", "Skip", "Home", "Related", "Search", "Search aria", "Powered by",
          "Create Post", "Mod", "Manage", "Notifications", "Nav", "Log in",
          "Create account", "Close", "<svg/>", "<svg/>", "<svg/>", "<svg/>",
          "<svg/>", "<svg/>", "<svg/>", "<svg/>", rr
        ]
        req = [
          internal_nav, signed_in, embedded, rng.rand(2).zero?,
          feed_types.sample(random: rng), controllers.sample(random: rng),
          rng.rand(2).zero?, rng.rand(2).zero?, rng.rand(2).zero?,
          rng.rand(2).zero?, rng.rand(2).zero?, !embedded,
          rng.rand(2).zero? ? 1 : nil, "flag_a", "2026-12-14", 1_797_278_400 + i,
          ERB::Util.h(comm), "<meta name=\"x\">", "", "<main>Body #{i}</main>",
          "stories stories-show", "stories-show",
          rng.rand(4).zero? ? ERB::Util.h(tricky_strings.sample(random: rng)) : nil,
          rng.rand(2).zero? ? i + 1 : nil, rng.rand(2).zero? ? "Article" : nil,
          rng.rand(4).zero? ? tricky_strings.sample(random: rng) : nil,
          rng.rand(4).zero? ? "<div>Hero</div>" : nil,
          "{&quot;en&quot;:{}}",
          signed_in ? "<style>.u{}</style>" : "",
          rng.rand(2).zero? ? "<aside/>" : "",
          signed_in ? "<nav/>" : "",
          "<footer>F</footer>",
          signed_in ? "<div id=\"sf-modal\"/>" : "",
          "#102030", "create-cls", "/", "/search", "/new", "/mod", "/manage", "/notifications",
          "/enter", "/enter?state=new-user",
          custom_org_bg, custom_org_bg ? "#ffffff" : nil, custom_org_bg ? "#334455" : nil,
          render_bottom,
          render_bottom && rng.rand(2).zero? ? "https://dev.to/redirect?a='b'" : nil,
          render_bottom ? "https://dev.to" : nil
        ]
        actual = described_class.ssr_render_application_layout(ctx, req)
        expected = legacy_ssr_application_layout(ctx, req)
        expect(actual).to eq(expected), "layout mismatch on iter #{i}"
      end
    end

    it "matches legacy_ssr_article_page_meta exactly across 1,000 randomized articles" do
      rng = Random.new(202_612_03)
      1_000.times do |i|
        args = [
          i + 1,
          "https://dev.to/u#{i}/post-#{i}?a=1&b=2",
          tricky_strings.sample(random: rng),
          rng.rand(3).zero? ? "" : "rust, ruby",
          rng.rand(3).zero? ? "" : "coding, dev",
          "https://dev.to/u#{i}/post-#{i}",
          tricky_strings.sample(random: rng),
          tricky_strings.sample(random: rng),
          tricky_strings.sample(random: rng),
          "thepracticaldev",
          "alice_#{i}",
          (i % 10).to_s,
          rng.rand(2).zero?,
          "https://dev.to/social-#{i}.png",
          rng.rand(2).zero?,
        ]
        expect(described_class.ssr_render_article_page_meta(args)).to eq(legacy_ssr_article_page_meta(args))
      end
    end

    it "matches legacy_ssr_article_actions exactly across 1,000 randomized action bars" do
      rng = Random.new(202_612_04)
      1_000.times do |i|
        title = tricky_strings.sample(random: rng)
        desc = tricky_strings.sample(random: rng)
        share_url = "https://dev.to/user_#{i}/post-#{i}?a=1&b=two words"
        dyn = [
          rng.rand(4) != 0,
          rng.rand(2).zero?,
          rng.rand(2).zero?,
          "/user_#{i}/post-#{i}",
          share_url,
          title,
          desc,
          tricky_strings.sample(random: rng),
          "#{title.strip} by @alice_#{i}",
          "#DEVCommunity",
          i,
          rng.rand(2).zero? ? "<button class=\"fav\"/>" : "",
          rng.rand(2).zero? ? "<button class=\"fav-dd\"/>" : "",
        ]
        expect(described_class.ssr_render_article_actions(actions_static, reaction_cats, dyn))
          .to eq(legacy_ssr_article_actions(actions_static, reaction_cats, dyn))
      end
    end

    it "matches legacy_ssr_article_sticky_nav_articles exactly across 1,000 randomized cards" do
      rng = Random.new(202_612_05)
      1_000.times do |i|
        meta = [
          rng.rand(2).zero?,
          tricky_strings.sample(random: rng),
          "/actor_#{i}",
          "More from __FOREM_ACTOR__",
          tricky_strings.sample(random: rng),
          "https://dev.to",
          "Trending on __FOREM_APP__",
          "<svg id=\"fire\"/>",
        ]
        items = Array.new(rng.rand(0..4)) do |j|
          [
            "/u#{i}/p#{j}",
            tricky_strings.sample(random: rng),
            rng.rand(2).zero? ? %w[rust ruby] : [],
            tricky_strings.sample(random: rng),
            "/avatar-#{j}.png",
          ]
        end.flatten(1)
        expect(described_class.ssr_render_article_sticky_nav_articles(meta, items))
          .to eq(legacy_ssr_article_sticky_nav_articles(meta, items))
      end
    end

    it "matches legacy_ssr_article_show exactly across 1,000 randomized full article pages" do
      rng = Random.new(202_612_06)
      mounts = ["", "/sub-a", "/sub-b"]
      orders = %w[top latest oldest]
      types = %w[full_post status]

      1_000.times do |i|
        mount = mounts[i % mounts.size]
        signed_in = rng.rand(2).zero?
        internal_nav = rng.rand(3).zero?
        is_org = rng.rand(2).zero?
        type_of = types.sample(random: rng)
        media_kind = rng.rand(0..3)
        title = tricky_strings.sample(random: rng)
        show_static = [
          "DEV & Co", "#DEVCommunity", rng.rand(2).zero? ? "software" : "",
          "Article actions", "Video processing", "#{mount}/stories/feed/pinned_article",
          "for __FOREM_ORG__", "Edited __FOREM_DATE__", "Crossposted on __FOREM_URL____FOREM_ON__",
          " on __FOREM_DATE__", "<svg id=\"bot\"/>", "%b %-d", "%b %-d, %Y",
          "Close", "Sort", "<svg id=\"exp\"/>", "Sort by", "<svg id=\"chk\"/>",
          "Top", "Top desc", "Latest", "Latest desc", "Oldest", "Oldest desc",
          "Subscribe", "Locked", "<script src=\"/cf.js\"></script>", "Template preamble",
          "/logo.png", "Add to discussion", "Add to discussion", "Personal", "Mod",
          "#{mount}/settings/response-templates", "Create", "Manage templates",
          "Submit", "Preview", "Cancel", "Please __FOREM_SIGN_IN__", "sign in",
          "Some hidden __FOREM_INFO__", "learn more", "Conduct", "Code of Conduct", "Report Abuse",
          "Author details", "Status placeholder", "Status aria", "Post", en_months,
          "#{mount}/t/", "#{mount}/comments"
        ]
        dyn = [
          signed_in, internal_nav, false, 2026, "2026-12-15 12:00:00 UTC",
          i + 1, "/owner_#{i}/slug-#{i}", title, "slug-#{i}", type_of,
          title, rng.rand(4) != 0, rng.rand(4).zero?,
          rng.rand(3).zero? ? tricky_strings.sample(random: rng) : nil,
          "rust, ruby", "rust,ruby", rng.rand(2).zero? ? "2,3" : "",
          rng.rand(5).zero?, rng.rand(4) != 0, "Unpublished", "Draft text", "Edit",
          rng.rand(5).zero?, rng.rand(2).zero? ? "en" : nil,
          rng.rand(3).zero? ? i + 1 : nil, rng.rand(0..50), rng.rand(2).zero?,
          rng.rand(2).zero?, "https://dev.to/owner_#{i}/slug-#{i}",
          tricky_strings.sample(random: rng), "#{title} by @author", "", "",
          media_kind,
          media_kind == 2 ? "<video/>" : "https://media.example/m#{i}",
          media_kind == 3 ? "420" : "Video title",
          title,
          rng.rand(5) != 0, rng.rand(2).zero?, rng.rand(3).zero?, rng.rand(3).zero?,
          rng.rand(4).zero?, rng.rand(4).zero? ? "<script src=\"/anim.js\"></script>" : "",
          "<script src=\"/top.js\"></script>", rng.rand(4).zero? ? "<script src=\"/cue.js\"></script>" : "",
          rng.rand(2).zero? ? '{"@type":"Article"}' : nil,
          "https://dev.to/owner_#{i}/slug-#{i}", "Desc and tags",
          7, "Author Name", "author_#{i}", tricky_strings.sample(random: rng), "/author.png",
          rng.rand(5).zero?, rng.rand(2).zero? ? "<img class=\"sub\"/>" : "", "",
          is_org ? "Acme & Org" : nil, is_org ? "/acmeorg" : nil, is_org ? "/acme.png" : nil,
          rng.rand(4).zero? ? nil : 1_765_800_000, rng.rand(0..30), 0, rng.rand(2).zero? ? 2026 : 2024,
          "Posted on __FOREM_DATE__", rng.rand(4).zero? ? "and CoAuthor" : nil,
          rng.rand(3).zero? ? 1_765_900_000 : nil, 0, 2026,
          rng.rand(4).zero? ? "blog.example" : nil, rng.rand(4).zero? ? "https://blog.example/p" : nil,
          rng.rand(0..2), rng.rand(4).zero? ? 1_704_067_200 : nil, 0, 2024,
          rng.rand(3).zero?, "AI assisted", "AI",
          rng.rand(4).zero? ? "<p>Context note</p>" : nil,
          "<p>Article body #{i}</p>", rng.rand(3).zero?, "Cue message",
          rng.rand(3).zero? ? "/bb/1" : nil, rng.rand(3).zero? ? "/bb/2" : nil,
          rng.rand(3).zero? ? "/bb/3" : nil, rng.rand(3).zero? ? "/bb/4" : nil,
          rng.rand(3).zero? ? "/bb/5" : nil, rng.rand(3).zero? ? "/bb/6" : nil,
          rng.rand(3).zero? ? "/bb/7" : nil,
          rng.rand(2).zero? ? 10 : nil, orders.sample(random: rng),
          "Top comments (__FOREM_NUM__)", "5",
          rng.rand(4).zero?, rng.rand(2).zero? ? "Off-topic" : nil,
          rng.rand(5).zero? ? "<div>Custom Form</div>" : nil,
          rng.rand(3).zero?, rng.rand(3).zero? ? "Draft comment" : "", "/cancel",
          rng.rand(4).zero? ? "admin-only" : nil, "<div>Trees</div>",
          signed_in ? "<div>HideModal</div>" : "", "View all comments", "<div>Bottom</div>",
          rng.rand(2).zero? ? "#3b49df" : "bad-color", "#ffffff",
          "<div>Stickies</div>", signed_in ? "<div>ModModals</div>" : "",
          "<script src=\"/bottom.js\"></script>", rng.rand(3).zero?,
          rng.rand(3).zero? ? "<div>Liquid</div>" : nil, rng.rand(3).zero? ? "https://dev.to/p" : nil,
          is_org ? "acmeorg" : "author_#{i}"
        ]
        profile_card = [
          !is_org, is_org, is_org ? "/acmeorg" : "/author_#{i}", "/av.png",
          tricky_strings.sample(random: rng), "", "", "Follow", '{"id":7}', "Follow user",
          rng.rand(2).zero? ? tricky_strings.sample(random: rng) : nil, "",
          rng.rand(2).zero?, "a@example.com", rng.rand(2).zero? ? "NYC" : nil,
          1_704_067_200, 0,
          is_org && rng.rand(2).zero? ? "<p>CTA</p>" : nil,
          is_org && rng.rand(2).zero? ? "Join us" : nil,
          is_org && rng.rand(2).zero? ? "https://acme.example" : nil,
          "Email", "Location", "Joined", "%b %-d", "%b %-d, %Y"
        ]
        profile_fields = rng.rand(2).zero? ? %w[Work Engineer] : []
        tag_pills = type_of == "full_post" ? ["rust", "#dea584", "ruby", "bad"] : []
        col = if rng.rand(3).zero?
                col_len = rng.rand(2..7)
                flat_col = (1..col_len).flat_map do |k|
                  [i + k, "slug-#{k}", "/p/#{k}", "Part #{k}", "/c#{k}.png", "Published"]
                end
                ["<a href=\"/s\">Series</a>", "Expand", "...", "#{col_len - 4} more", flat_col]
              end
        body_notices = rng.rand(4).zero? ? [1, "site", "en", "Notice <1>", 1_704_067_200, 0, "<p>Body</p>"] : []
        disc_notices = rng.rand(4).zero? ? [2, "author", "en", "Disc <2>", 1_704_067_200, 0, "<p>Disc</p>"] : []
        extra_scripts = rng.rand(3).zero? ? ["initPoll();"] : []
        quickie_sf = signed_in && rng.rand(2).zero? ? [1, "DEV", true, 2, "Sub", false] : []

        actual = described_class.ssr_render_article_show(
          actions_static, show_static, reaction_cats, dyn, profile_card, profile_fields,
          tag_pills, col, body_notices, disc_notices, extra_scripts, quickie_sf
        )
        expected = legacy_ssr_article_show(
          actions_static, show_static, reaction_cats, dyn, profile_card, profile_fields,
          tag_pills, col, body_notices, disc_notices, extra_scripts, quickie_sf
        )
        expect(actual).to eq(expected), "article_show mismatch on iter #{i}"
      end
    end

    it "matches legacy_ssr_user_meta exactly across 1,000 randomized profiles" do
      rng = Random.new(202_612_07)
      1_000.times do |i|
        args = [
          "https://dev.to/user_#{i}",
          tricky_strings.sample(random: rng),
          rng.rand(3).zero? ? "" : "developers, software",
          tricky_strings.sample(random: rng),
          "https://dev.to/u#{i}.png",
          tricky_strings.sample(random: rng),
          "thepracticaldev",
          "user_#{i}",
          rng.rand(2).zero?,
          "https://dev.to/feed/user_#{i}",
          tricky_strings.sample(random: rng),
          rng.rand(2).zero?,
        ]
        expect(described_class.ssr_render_user_meta(args)).to eq(legacy_ssr_user_meta(args))
      end
    end

    it "matches legacy_ssr_user_profile_header across 1,000 randomized profiles and defers HTML5 fields" do
      rng = Random.new(202_612_08)
      header_static = [
        "Follow", "<svg/>", "Admin", "<svg/>", "<svg/>", "Joined __FOREM_DATE__",
        "<svg/>", "<svg/>", "%b %-d", "%b %-d, %Y", en_months, "<svg/>"
      ]

      1_000.times do |i|
        use_override = rng.rand(4).zero?
        badge_count = [0, 3, 7, 13].sample(random: rng)
        badges_flat = (1..badge_count).flat_map do |b|
          [b, "Badge & #{b}", "Desc <#{b}>", "/b#{b}.png", b == 1 ? 2 : 1, "Earned #{b}"]
        end
        social_links = rng.rand(2).zero? ? ["https://github.com/u#{i}", "<svg id=\"gh\"/>"] : []
        header_fields = if use_override || rng.rand(3).zero?
                          []
                        else
                          ["Work", plain_sidebar_strings.sample(random: rng)]
                        end
        dyn = [
          i + 1, "user_#{i}", tricky_strings.sample(random: rng),
          rng.rand(4).zero?, rng.rand(2).zero?, rng.rand(2).zero?,
          rng.rand(3).zero? ? "bad-bg" : "#123456",
          "/avatar-#{i}.png", "{\"id\":#{i + 1},\"name\":\"User's\"}",
          "Block @u", "Flag @u", "Spam", "/admin/u/#{i + 1}",
          "https://dev.to/user_#{i}", "/user_#{i}.json",
          rng.rand(3).zero? ? "<img class=\"sub\"/>" : "",
          rng.rand(3).zero? ? "<img class=\"lead\"/>" : "",
          tricky_strings.sample(random: rng),
          rng.rand(2).zero? ? tricky_strings.sample(random: rng) : nil,
          1_704_067_200 + (i * 86_400), 0,
          rng.rand(2).zero?, "u#{i}@example.com",
          rng.rand(2).zero? ? "https://example.com/u#{i}" : nil,
          badge_count, "View all #{badge_count} badges", "More info about @user_#{i}",
          use_override ? "  <div class=\"profile-header__bottom fs-base\"><p>Loofah #{i}</p></div>\n" : nil
        ]
        actual = described_class.ssr_render_user_profile_header(
          header_static, dyn, social_links, header_fields, badges_flat
        )
        expected = legacy_ssr_user_profile_header(
          header_static, dyn, social_links, header_fields, badges_flat
        )
        expect(actual).to eq(expected), "user_profile_header mismatch on iter #{i}"
      end

      # Out-of-domain HTML5 in profile fields defers cleanly to Ruby/Loofah
      defer_dyn = [
        1, "jose", "José García", false, false, true, "#123456", "/a.png", "{}",
        "", "", "", "", "https://dev.to/jose", "/jose.json", "", "", "Bio", nil,
        1_704_067_200, 0, false, "", nil, 0, "", "More", nil
      ]
      expect(described_class.ssr_render_user_profile_header(
               header_static, defer_dyn, [], ["Work", "<p>Nested</p>"], []
             )).to be_nil
    end

    it "matches legacy_ssr_user_sidebar_additional exactly across 1,000 randomized sidebars" do
      rng = Random.new(202_612_09)
      sidebar_static = ["<svg/>", "Badges", "All badges", "Organizations", "GitHub Repositories", "Fork"]

      1_000.times do |i|
        badge_count = rng.rand(0..9)
        badges_flat = (1..badge_count).flat_map do |b|
          [b, "Badge #{b}", "Desc #{b}", "/b#{b}.png", b == 1 ? 2 : 1, "Ind #{b}"]
        end
        orgs_flat = Array.new(rng.rand(0..3)) do |o|
          ["org-#{o}", tricky_strings.sample(random: rng), "/org-#{o}.png"]
        end.flatten(1)
        repos_flat = Array.new(rng.rand(0..3)) do |r|
          [
            "https://github.com/u/r#{r}",
            "repo-#{r}",
            rng.rand(3).zero? ? nil : "Fast :rocket: #{tricky_strings.sample(random: rng)}",
            rng.rand(2).zero?,
            rng.rand(2).zero? ? "Rust" : nil,
            rng.rand(0..500),
            "#{r + 1} stars",
          ]
        end.flatten(1)
        actual = described_class.ssr_render_user_sidebar_additional(
          sidebar_static, badge_count, badges_flat, orgs_flat, repos_flat
        )
        expected = legacy_ssr_user_sidebar_additional(
          sidebar_static, badge_count, badges_flat, orgs_flat, repos_flat
        )
        expect(actual).to eq(expected), "user_sidebar_additional mismatch on iter #{i}"
      end
    end

    it "matches legacy_ssr_user_sidebar_profile_details across 1,000 randomized cards and defers HTML5" do
      rng = Random.new(202_612_10)
      1_000.times do |i|
        fields = Array.new(rng.rand(0..4)) do |k|
          ["Field #{k}", plain_sidebar_strings.sample(random: rng)]
        end.flatten(1)
        actual = described_class.ssr_render_user_sidebar_profile_details(fields)
        expected = legacy_ssr_user_sidebar_profile_details(fields)
        expect(actual).to eq(expected), "user_sidebar_profile_details mismatch on iter #{i}"
      end

      expect(described_class.ssr_render_user_sidebar_profile_details(["Work", "<p>Nested</p>"])).to be_nil
    end

    it "matches legacy_ssr_user_sidebar_stats exactly across 1,000 randomized stat cards" do
      rng = Random.new(202_612_11)
      1_000.times do |i|
        args = [
          "<svg id=\"p\"/>", "#{i} #{tricky_strings.sample(random: rng)}",
          "<svg id=\"c\"/>", "#{i * 2} comments written",
          "<svg id=\"t\"/>", "#{i % 15} tags followed"
        ]
        expect(described_class.ssr_render_user_sidebar_stats(args)).to eq(legacy_ssr_user_sidebar_stats(args))
      end
    end

    it "matches legacy_ssr_user_profile_page exactly across 1,000 randomized profile pages" do
      rng = Random.new(202_612_12)
      1_000.times do |i|
        args = [
          rng.rand(2).zero?,
          rng.rand(2).zero?,
          rng.rand(2).zero? ? '{"@type":"Person"}' : nil,
          "<header>Header #{i}</header>",
          "{\"user_id\":#{i + 1},\"q\":\"#{tricky_strings.sample(random: rng)}\"}",
          rng.rand(2).zero? ? "articles" : "comments",
          rng.rand(2).zero? ? "base-feed" : "week",
          "<div>Add</div>",
          "<div>Details</div>",
          "<div>Stats</div>",
          "<article>Feed #{i}</article>",
          tricky_strings.sample(random: rng),
          "<script src=\"/profile.js\"></script>",
        ]
        expect(described_class.ssr_render_user_profile_page(args)).to eq(legacy_ssr_user_profile_page(args))
      end
    end
  end
end
