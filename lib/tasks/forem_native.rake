# rubocop:disable Metrics/BlockLength
namespace :forem_native do
  desc "Benchmark only transcript HTML highlighting/marker substitutions (throughput and allocations)"
  task benchmark_transcript: :environment do
    unless ForemNative::Native.respond_to?(:postprocess_transcript_html)
      raise "Missing native transcript symbol; rebuild with `bundle exec rake forem_native:compile` before benchmarking"
    end

    require "benchmark/ips"
    require "memory_profiler"

    # The original three substitutions, retained as the benchmark oracle.
    legacy = lambda do |html|
      html = html.gsub(%r{<pre><code class="(\w+)">(.*?)</code></pre>}m) do
        lang = Regexp.last_match(1)
        code = CGI.unescapeHTML(Regexp.last_match(2))
        begin
          highlighted = ForemNative.syntax_highlight_html(code, lang)
          raise StandardError, "syntax highlight unavailable" if highlighted.nil?

          %(<pre class="highlight #{lang}"><code>#{highlighted}</code></pre>)
        rescue StandardError
          %(<pre class="highlight"><code>#{CGI.escapeHTML(code)}</code></pre>)
        end
      end
      html = html.gsub(%r{<pre><code>(.*?)</code></pre>}m) do
        %(<pre class="highlight"><code>#{Regexp.last_match(1)}</code></pre>)
      end
      html.gsub("[REDACTED]", '<span class="agent-session-redacted">[REDACTED]</span>')
    end
    native = ->(html) { AgentSessionRenderers::MarkdownRenderer.highlight_code_blocks(html, redact: true) }
    code_output = "command output\n" * 10
    workloads = {
      "dense (60 untagged blocks, 120 markers)" =>
        "<p>Transcript 日本語 🚀 [REDACTED]</p>\n" \
        "<pre><code>value &amp; data\r\n[REDACTED]\n#{code_output}</code></pre>\n" * 60,
      "prose (0 blocks, 0 markers)" =>
        "ordinary transcript prose " * (14_976 / 26)
    }

    workloads.each do |label, sample|
      raise "Transcript benchmark parity failure (#{label})" unless native.call(sample) == legacy.call(sample)

      puts "Transcript HTML helper [#{label}]: #{sample.bytesize} bytes"
      Benchmark.ips do |x|
        x.config(warmup: 0.5, time: 1.5)
        x.report("Legacy") { legacy.call(sample) }
        x.report("ForemNative") { native.call(sample) }
        x.compare!
      end
      { "Legacy" => legacy, "ForemNative" => native }.each do |name, implementation|
        report = MemoryProfiler.report { 10.times { implementation.call(sample) } }
        puts "#{name} (10 calls): #{report.total_allocated} objects; #{report.total_allocated_memsize} bytes"
      end
    end
  end

  desc "Compile the forem_native Rust extension into gems/forem_native/lib/forem_native"
  task compile: :environment do
    require "forem_native"
    abort("Failed to compile forem_native (is `cargo` installed?)") unless ForemNative::Builder.compile!
    ForemNative.load_native!
    puts "Compiled #{ForemNative::Builder.extension_binary_path} (available?: #{ForemNative.available?})"
  end

  desc "Run Rust unit tests and Clippy lints for forem_native"
  task rust_test: :environment do
    require "forem_native"
    Dir.chdir(ForemNative::Builder::GEM_ROOT) do
      sh "cargo test --workspace"
      sh "cargo clippy --workspace --all-targets -- -D warnings"
    end
  end

  desc "Clean compiled Rust artifacts and staged shared libraries"
  task clean: :environment do
    require "forem_native"
    FileUtils.rm_f(ForemNative::Builder.extension_binary_path)
    Dir.chdir(ForemNative::Builder::GEM_ROOT) do
      sh "cargo clean" if ForemNative::Builder.cargo_available?
    end
  end

  desc "Run throughput (benchmark-ips) and allocation (memory_profiler) benchmarks for forem_native"
  task benchmark: %i[
    environment
    benchmark_extractors
    benchmark_comment_tree
    benchmark_api_comments
    benchmark_api_articles
    benchmark_api_users_orgs
    benchmark_api_collections
    benchmark_rss_feed
    benchmark_sanitized_text_preview
    benchmark_homepage_articles
    benchmark_reactions
    benchmark_story_cards
    benchmark_image_ops
    benchmark_html_postprocess
    benchmark_html_finalize
    benchmark_comment_title
    benchmark_billboard_html
    benchmark_redcarpet_pipeline
    benchmark_sitemap_xml
    benchmark_analytics_activity
    benchmark_stories_feed
    benchmark_processed_html_final
    benchmark_search_results
    benchmark_notifications_bulk_upsert
    benchmark_article_activity
    benchmark_article_score
    benchmark_json_ld
    benchmark_enrich_image_attributes
    benchmark_notifications_reactions_comments
    benchmark_notifications_follow_mention_milestone_badge
    benchmark_spam_detection
    benchmark_agent_pages
    benchmark_rss_sanitize
    benchmark_rendered_markdown_sanitize
    benchmark_comment_article_html
    benchmark_svg_icon_sanitize
    benchmark_sidebar_email_sanitize
    benchmark_agent_pages_routing_and_slim_html
    benchmark_agent_pages_html
    benchmark_redaction_metadata
    benchmark_ssr
  ] do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    sample_markdown = <<~MD * 60
      ---
      title: Rewriting Rails Hot Paths in Rust with Magnus
      published: true
      tags: ruby, rust, performance, rails
      ---

      ## Why In-Process Native Extensions Matter

      In a high-traffic Rails application like Forem, allocation-heavy string transformations
      create thousands of transient Ruby String and Array objects on every article render.
      By moving pure compute into `forem_core` and exposing it via `magnus`, we eliminate
      heap allocations and speed up execution by an order of magnitude! 🚀
    MD

    legacy_ruby_calculate = lambda do |content|
      (content.to_s.split(/\W+/).count / 275.0).ceil
    end

    ruby_mem = MemoryProfiler.report { 10.times { legacy_ruby_calculate.call(sample_markdown) } }
    rust_mem = MemoryProfiler.report { 10.times { ForemNative.calculate_reading_time(sample_markdown) } }

    puts "Sample size: #{sample_markdown.bytesize} bytes (#{ForemNative.split_word_count(sample_markdown)} tokens)"
    puts "Ruby Legacy allocations (10 runs): " \
         "#{ruby_mem.total_allocated} objects (#{ruby_mem.total_allocated_memsize} bytes)"
    puts "Rust Magnus allocations (10 runs): " \
         "#{rust_mem.total_allocated} objects (#{rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby (legacy split + count)") do
        legacy_ruby_calculate.call(sample_markdown)
      end
      x.report("Rust (magnus + forem_core)") do
        ForemNative.calculate_reading_time(sample_markdown)
      end
      x.compare!
    end

    puts "\n=== /stories/feed Custom Feed Pipeline Benchmark (FeedConfig + Articles::Feeds::Custom) ==="
    now = Time.current
    recent_views = Array.new(60) do |i|
      [10_000 + i, (now - (i * 3).hours).utc.iso8601, 45]
    end
    embedding = Array.new(768) { |i| (((i % 20) * 0.05) - 0.5).round(4) }
    tags = Array.new(25) { |i| "tag_#{i}" }
    labels = %w[featured_candidate staff_pick evergreen]
    alltime_users = (1..200).to_a
    recent_users = (201..250).to_a
    alltime_orgs = (1..40).to_a
    recent_orgs = (41..50).to_a
    candidate_articles = (1..35).to_a

    activity_mock = UserActivity.new(
      recently_viewed_articles: recent_views,
      alltime_users: alltime_users,
      recent_users: recent_users,
      alltime_organizations: alltime_orgs,
      recent_organizations: recent_orgs,
      alltime_subforems: [1, 2, 3],
      recent_subforems: [1, 2],
      recent_tags: tags.first(10),
      alltime_tags: tags.last(15),
      recent_labels: labels,
      interest_embedding: embedding,
    )

    setting_mock = Struct.new(:minimize_ai_feed_ai?, :hide_fully_autonomous_feed_ai?).new(true, false)
    user_mock = Struct.new(
      :id,
      :user_activity,
      :cached_following_users_ids,
      :cached_following_organizations_ids,
      :cached_followed_tag_names,
      :cached_languages,
      :setting,
    ).new(1, activity_mock, alltime_users, alltime_orgs, tags, %w[en es], setting_mock)

    feed_config = FeedConfig.new(
      feed_success_weight: 2.5,
      comment_score_weight: 1.5,
      score_weight: 3.0,
      organization_follow_weight: 4.0,
      user_follow_weight: 5.0,
      follow_status_weight: 2.0,
      tag_follow_weight: 6.0,
      subforem_follow_weight: 1.5,
      label_match_weight: 3.5,
      recency_weight: 7.0,
      comment_recency_weight: 4.5,
      lookback_window_weight: 5.5,
      precomputed_selections_weight: 0.0,
      recent_article_suppression_rate: 8.0,
      published_today_weight: 3.0,
      general_past_day_bonus_weight: 2.0,
      recently_active_past_day_bonus_weight: 1.25,
      recent_subforem_weight: 0.75,
      semantic_similarity_weight: 10.0,
      ai_disclosure_matching_weight: 12.0,
      autonomous_ai_penalty_weight: 20.0,
      featured_weight: 4.0,
      favorited_weight: 4.5,
      status_weight: 1.0,
      clickbait_score_weight: 5.0,
      compellingness_score_weight: 6.0,
      language_match_weight: 7.0,
      randomness_weight: 8.0,
      recent_page_views_shuffle_weight: 1.25,
      shuffle_weight: 1.5,
      recent_tag_count_min: 3,
      recent_tag_count_max: 5,
      all_time_tag_count_min: 3,
      all_time_tag_count_max: 5,
    )

    custom_feed = Articles::Feeds::Custom.new(
      user: user_mock,
      number_of_articles: 35,
      page: 1,
      feed_config: feed_config,
    )
    sample_article = Article.new(video_duration_in_seconds: 325)

    legacy_pipeline = lambda do
      FeedConfig.__send__(:legacy_active_user_days, recent_views, 7.days.ago)
      feed_config.__send__(:legacy_score_sql, user_mock)
      custom_feed.__send__(:legacy_calculate_dynamic_shuffle_count, recent_views.first[1], 1.25)
      custom_feed.__send__(:legacy_weighted_shuffle, candidate_articles, 1.5)
      35.times { sample_article.__send__(:legacy_video_duration_in_minutes) }
    end

    native_pipeline = lambda do
      FeedConfig.active_user?(user_mock)
      feed_config.score_sql(user_mock)
      custom_feed.__send__(:calculate_dynamic_shuffle_count)
      custom_feed.__send__(:weighted_shuffle, candidate_articles, 1.5)
      35.times { sample_article.video_duration_in_minutes }
    end

    legacy_pipeline.call
    native_pipeline.call

    feed_ruby_mem = MemoryProfiler.report { 10.times { legacy_pipeline.call } }
    feed_rust_mem = MemoryProfiler.report { 10.times { native_pipeline.call } }

    puts "Feed Pipeline Ruby Legacy allocations (10 runs): " \
         "#{feed_ruby_mem.total_allocated} objects (#{feed_ruby_mem.total_allocated_memsize} bytes)"
    puts "Feed Pipeline Rust Magnus allocations (10 runs): " \
         "#{feed_rust_mem.total_allocated} objects (#{feed_rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (/stories/feed pipeline)") do
        legacy_pipeline.call
      end
      x.report("Rust Magnus (/stories/feed pipeline)") do
        native_pipeline.call
      end
      x.compare!
    end

    puts "\n=== Markdown & Codeblock Processing Pipeline Benchmark (FixAll + Finalize Preprocess + Codeblocks) ==="
    pipeline_markdown = <<~MD * 15
      ---
      title: Deep Dive into Native Rust Pipelines
      description: How fused single-pass kernels eliminate intermediate Ruby allocations
      Published: true
      tags: #ruby #rust #performance #webdev
      ---

      Hello @_dev_team_! Here is a table with escaped pipes:
      | Feature | Status |
      |---|---|
      | Fused FixAll\\|Finalize | Fast\\|Safe |

                      - Deeply nested [Forem Repo](https://github.com/forem/forem)

      ```
      def compute(items)
        items.map(&:to_s)
      end
      ```

      ```ruby
      {% raw %}
      puts "Already labeled codeblock"
      {% endraw %}
      ```

      ```
      const total = items.reduce((a, b) => a + b, 0);
      ```
    MD

    detected_langs = Array.new(30) { |i| i.even? ? "ruby" : "javascript" }
    parser_instance = MarkdownProcessor::Parser.new(pipeline_markdown)
    article_struct = Struct.new(:body_markdown).new(pipeline_markdown)
    detector_instance = Articles::DetectCodeBlockLanguages.new(article_struct)

    fixer_class = MarkdownProcessor::Fixer::FixAll
    legacy_md_pipeline = lambda do
      fixed = fixer_class.__send__(:legacy_add_quotes_to_section, pipeline_markdown, section: "title")
      fixed = fixer_class.__send__(:legacy_add_quotes_to_section, fixed, section: "description")
      fixed = fixer_class.__send__(:legacy_lowercase_published, fixed)
      fixed = fixer_class.__send__(:legacy_convert_new_lines, fixed)
      fixed = fixer_class.__send__(:legacy_split_tags, fixed)
      fixed = fixer_class.__send__(:legacy_underscores_in_usernames, fixed)

      parser_instance.__send__(:legacy_xss_attempt?, fixed)
      preprocessed = parser_instance.__send__(:legacy_convert_deeply_nested_links_to_html, fixed)
      preprocessed = parser_instance.__send__(:legacy_convert_escaped_pipes_outside_codeblocks, preprocessed)
      preprocessed = parser_instance.__send__(:legacy_convert_code_tags_to_triple_backticks, preprocessed)
      parser_instance.__send__(:legacy_escape_liquid_tags_in_codeblock, preprocessed)

      Articles::DetectCodeBlockLanguages.__send__(:legacy_contains_unlabeled_code_blocks?, fixed)
      detector_instance.__send__(:legacy_extract_unlabeled_blocks)
      detector_instance.__send__(:legacy_apply_languages, detected_langs)
    end

    native_md_pipeline = lambda do
      fixed = MarkdownProcessor::Fixer::FixAll.call(pipeline_markdown)
      parser_instance.preprocess_for_finalize(fixed)
      Articles::DetectCodeBlockLanguages.contains_unlabeled_code_blocks?(fixed)
      ForemNative.extract_unlabeled_code_blocks(fixed)
      ForemNative.apply_code_block_languages(fixed, detected_langs)
    end

    legacy_md_pipeline.call
    native_md_pipeline.call

    md_ruby_mem = MemoryProfiler.report { 10.times { legacy_md_pipeline.call } }
    md_rust_mem = MemoryProfiler.report { 10.times { native_md_pipeline.call } }

    puts "Markdown Pipeline Ruby Legacy allocations (10 runs): " \
         "#{md_ruby_mem.total_allocated} objects (#{md_ruby_mem.total_allocated_memsize} bytes)"
    puts "Markdown Pipeline Rust Magnus allocations (10 runs): " \
         "#{md_rust_mem.total_allocated} objects (#{md_rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (Markdown & Codeblock pipeline)") do
        legacy_md_pipeline.call
      end
      x.report("Rust Magnus (Markdown & Codeblock pipeline)") do
        native_md_pipeline.call
      end
      x.compare!
    end

    puts "\n=== Feed Scoring, UserActivity & Analytics Heatmap Pipeline Benchmark ==="
    tag_struct = Struct.new(:name, :points)
    followed_tags = %w[ruby rust javascript webdev ai career devops postgres].each_with_index.map do |name, idx|
      tag_struct.new(name, (idx + 1) * 1.5)
    end
    user_bench = Struct.new(
      :id, :cached_following_users_ids, :cached_following_organizations_ids, :decorate, :setting
    ).new(
      42, (1..25).to_a, (1..10).to_a,
      Struct.new(:cached_followed_tags).new(followed_tags),
      Struct.new(:experience_level, :feed_ai_preference).new(5, "minimize_ai")
    )
    bench_article_class = Struct.new(
      :id, :user_id, :organization_id, :cached_tag_list, :cached_label_list,
      :experience_level_rating, :comments_count, :ai_disclosure_level, :subforem_id
    ) do
      def organization_id? = !organization_id.nil? && organization_id != 0
      def decorate = Struct.new(:cached_tag_list_array).new((cached_tag_list || "").split(", "))
    end
    bench_articles = Array.new(35) do |idx|
      bench_article_class.new(
        idx + 1, (idx % 30) + 1, idx.even? ? (idx % 12) + 1 : nil,
        "ruby, rust, webdev, tag#{idx % 5}", ["label_#{idx % 6}", "featured"],
        (idx % 9) + 1, idx * 2, %w[none some_ai fully_autonomous][idx % 3], (idx % 5) + 1
      )
    end
    score_calc = Articles::Feeds::ArticleScoreCalculatorForUser.new(user: user_bench)
    exp_feed_bench = Articles::Feeds::LargeForemExperimental.new(user: user_bench)
    exp_feed_bench.instance_variable_set(:@article_score_applicator, score_calc)
    end_date_bench = Date.new(2026, 10, 27)
    start_date_bench = end_date_bench - 364
    heatmap_svc = UserActivityHeatmapService.new(user_bench, end_date: end_date_bench, days: 365)
    art_by_day = (0...60).to_h { |i| [(start_date_bench + (i * 6)).iso8601, (i % 4) + 1] }
    com_by_day = (0...120).to_h { |i| [(start_date_bench + (i * 3)).iso8601, (i % 7) + 1] }
    react_by_day = (0...180).to_h { |i| [(start_date_bench + (i * 2)).iso8601, (i % 10) + 1] }
    recent_views_store = Array.new(100) { |i| [i + 1, "2026-10-27T12:00:00Z", (i % 60) + 5] }
    recent_sub_ids = Array.new(30) { |i| (i % 8) + 1 }
    followed_sub_ids = [2, 5, 7, 9]
    discoverable_sub_ids = (1..15).to_a

    legacy_scoring_heatmap_pipeline = lambda do
      bench_articles.each do |a|
        score_calc.score_followed_user(a) + score_calc.score_followed_organization(a) +
          score_calc.__send__(:legacy_score_followed_tags, a) +
          score_calc.__send__(:legacy_score_experience_level, a, 5) +
          score_calc.score_comments(a) + score_calc.__send__(:legacy_score_ai_disclosure, a)
      end
      recent_views_store.filter_map { |id, _ts, secs| id if secs > 29 }
      heatmap_svc.__send__(:legacy_build_payload, art_by_day, com_by_day, react_by_day)
      scores = Hash.new(0)
      recent_sub_ids.each { |id| scores[id] += 1 }
      followed_sub_ids.each { |id| scores[id] += 10 }
      act_ids = scores.keys.sort { |a, b| scores[b] <=> scores[a] }
      act_ids + (discoverable_sub_ids - act_ids)
    end
    native_scoring_heatmap_pipeline = lambda do
      bench_articles.each { |a| exp_feed_bench.score_single_article(a) }
      ForemNative.filter_tracked_article_ids(recent_views_store, 29)
      ForemNative.build_activity_heatmap_payload(
        start_date_bench.iso8601, end_date_bench.iso8601, art_by_day, com_by_day, react_by_day
      )
      ForemNative.order_subforem_ids(recent_sub_ids, followed_sub_ids, discoverable_sub_ids)
    end
    sh_ruby_mem = MemoryProfiler.report { 10.times { legacy_scoring_heatmap_pipeline.call } }
    sh_rust_mem = MemoryProfiler.report { 10.times { native_scoring_heatmap_pipeline.call } }
    puts "Scoring + Heatmap Pipeline Ruby Legacy allocations (10 runs): " \
         "#{sh_ruby_mem.total_allocated} objects (#{sh_ruby_mem.total_allocated_memsize} bytes)"
    puts "Scoring + Heatmap Pipeline Rust Magnus allocations (10 runs): " \
         "#{sh_rust_mem.total_allocated} objects (#{sh_rust_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (Feed Scoring + Heatmap pipeline)") { legacy_scoring_heatmap_pipeline.call }
      x.report("Rust Magnus (Feed Scoring + Heatmap pipeline)") { native_scoring_heatmap_pipeline.call }
      x.compare!
    end

    puts "\n=== RSS Feed Import Pipeline Benchmark ==="
    rss_items = Array.new(60) do |idx|
      "<item><title>Post #{idx}</title><link>https://blog.example.com/posts/#{idx}</link>" \
        "<description><![CDATA[<p>Paragraph #{idx}</p>]]></description></item>"
    end.join("\n")
    sample_rss_xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel>#{rss_items}</channel></rss>"
    sample_feed_html = "<p>Intro</p>\n\n<div><h2>Section</h2><p>Body text</p></div>" * 8
    sample_feed_md = "Intro\n```\n\n```\nHello&nbsp;world\u00A0![img](/a/b.png) " \
                     "<img src=\"rel.jpg\"> {% youtube dQw4w9WgXcQ\\_1 %}\n" * 6
    sample_feed_tags = ["Ruby on Rails", "web-dev", "sidekiq-perf", "rust", "extra"]
    sample_feed_author = "Jane Developer <jane+rss@example.com>"
    sample_feed_err = "Failed at /Users/dev/forem/app/services/feeds/import.rb:120:in `call'"

    legacy_rss_pipeline = lambda do
      sample_rss_xml.scan(%r{</item>}i)
      block_count = sample_feed_html.scan(/<\s*(p|div|h[1-6]|ul|ol|li|blockquote|pre|table|section|figure)[\s>]/i).size
      _is_html = block_count > sample_feed_html.scan(/\n\s*\n/).size
      cleaned = sample_feed_md
        .gsub("```\n\n```", "")
        .gsub(/&nbsp;|\u00A0/, " ")
        .gsub(/\{%\syoutube\s(.{11,18})\s%\}/) { |match| match.gsub("\\_", "_") }
      cleaned
        .gsub(%r{(<img\s[^>]*?src=["'])(?!https?://)([^"']+)(["'])}, '\1https://blog.example.com/\2\3')
        .gsub(%r{(!\[[^\]]*\]\()(?!https?://)([^)]+)(\))}, '\1https://blog.example.com\2\3')
      sample_feed_tags.first(4).map { |t| t.gsub(/[^[:alnum:]]/, "").slice(0, 20) }.join(",")
      sample_feed_author[/[\w.+-]+@[\w.-]+\.\w+/]
      sample_feed_author.sub(/<[^>]+>/, "").strip
      sample_feed_err.gsub(%r{/[\w/.-]+\.rb:\d+}, "[path]").truncate(500)
    end

    native_rss_pipeline = lambda do
      ForemNative.truncate_feed_xml_items(sample_rss_xml, 25)
      ForemNative.feed_html_content(sample_feed_html)
      cleaned = ForemNative.postprocess_feed_markdown(sample_feed_md)
      ForemNative.resolve_feed_markdown_images(
        cleaned, "https://blog.example.com", "https://blog.example.com/posts/1"
      )
      ForemNative.format_feed_tags(sample_feed_tags)
      ForemNative.extract_feed_author(sample_feed_author)
      ForemNative.sanitize_feed_error(sample_feed_err)
    end

    rss_ruby_mem = MemoryProfiler.report { 10.times { legacy_rss_pipeline.call } }
    rss_rust_mem = MemoryProfiler.report { 10.times { native_rss_pipeline.call } }
    puts "RSS Feed Import Ruby Legacy allocations (10 runs): " \
         "#{rss_ruby_mem.total_allocated} objects (#{rss_ruby_mem.total_allocated_memsize} bytes)"
    puts "RSS Feed Import Rust Magnus allocations (10 runs): " \
         "#{rss_rust_mem.total_allocated} objects (#{rss_rust_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (RSS Feed Import pipeline)") { legacy_rss_pipeline.call }
      x.report("Rust Magnus (RSS Feed Import pipeline)") { native_rss_pipeline.call }
      x.compare!
    end

    puts "\n=== ApplicationMetalController & BillboardEvent Pipeline Benchmark ==="
    metal_real_raw = SecureRandom.random_bytes(32)
    metal_encoded_real = Base64.urlsafe_encode64(metal_real_raw, padding: false)
    metal_global_token = OpenSSL::HMAC.digest(OpenSSL::Digest.new("SHA256"), metal_real_raw, "!real_csrf_token")
    metal_otp = SecureRandom.random_bytes(32)
    metal_xored = metal_global_token.bytes.each_with_index.map { |b, i| (b ^ metal_otp.getbyte(i)).chr }.join
    metal_masked_token = Base64.urlsafe_encode64(metal_otp + metal_xored, padding: false)
    metal_secret = Rails.application.secret_key_base
    metal_now = Time.current.utc
    metal_jwt = JWT.encode({ "user_id" => 42, "exp" => metal_now.to_i + 3600 }, metal_secret, "HS256")
    metal_billboard = Billboard.new(id: 555)
    metal_insert_attrs = {
      billboard: metal_billboard,
      category: "impression",
      context_type: "home",
      user_id: 42,
      article_id: 1001,
      geolocation: "US-NY",
      user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"
    }
    metal_raw_origins = "https://embed.example.com, https://partner.example.org"
    metal_uuid = "550e8400-e29b-41d4-a716-446655440000"

    metal_controller = Class.new(ApplicationMetalController) do
      attr_accessor :encoded_real_token

      def request
        @request ||= Struct.new(:env, :path, :request_method).new(
          { ActionController::RequestForgeryProtection::CSRF_TOKEN => encoded_real_token },
          "/bb_tabulations",
          "POST",
        )
      end
    end.new
    metal_controller.encoded_real_token = metal_encoded_real

    legacy_metal_pipeline = lambda do
      ActionController::RequestForgeryProtection.instance_method(:valid_authenticity_token?)
        .bind_call(metal_controller, {}, metal_masked_token)
      metal_controller.__send__(:legacy_decode_auth_token, metal_jwt)
      BillboardEvent.__send__(
        :legacy_add_impression_seconds_sql,
        id: "12345", user_id: 42, now: metal_now, seconds: 10, throttle: 9.seconds,
      )
      BillboardEvent.__send__(:legacy_create_with_async_commit_sql, metal_insert_attrs, now: metal_now)
      metal_raw_origins.split(",").map(&:strip).reject(&:empty?).include?("https://partner.example.org")
      Feeds::RecordConfigVisit::UUID_PATTERN.match?(metal_uuid)
      Digest::SHA256.digest("feed_events:42").unpack1("q>")
    end

    native_metal_pipeline = lambda do
      ForemNative.verify_authenticity_token(metal_masked_token, metal_encoded_real)
      ForemNative.verify_hs256_jwt(metal_jwt, metal_secret, metal_now.to_i)
      BillboardEvent.build_add_impression_seconds_sql(
        id: "12345", user_id: 42, now: metal_now, seconds: 10, throttle: 9.seconds,
      )
      BillboardEvent.build_create_with_async_commit_sql(metal_insert_attrs, now: metal_now)
      ForemNative.origin_in_comma_list("https://partner.example.org", metal_raw_origins)
      ForemNative.valid_uuid(metal_uuid)
      ForemNative.feed_events_advisory_lock_key(42)
    end

    metal_ruby_mem = MemoryProfiler.report { 10.times { legacy_metal_pipeline.call } }
    metal_rust_mem = MemoryProfiler.report { 10.times { native_metal_pipeline.call } }
    puts "Metal Pipeline Ruby Legacy allocations (10 runs): " \
         "#{metal_ruby_mem.total_allocated} objects (#{metal_ruby_mem.total_allocated_memsize} bytes)"
    puts "Metal Pipeline Rust Magnus allocations (10 runs): " \
         "#{metal_rust_mem.total_allocated} objects (#{metal_rust_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (ApplicationMetalController pipeline)") { legacy_metal_pipeline.call }
      x.report("Rust Magnus (ApplicationMetalController pipeline)") { native_metal_pipeline.call }
      x.compare!
    end

    puts "\n=== Phase 2 MetalTelemetryFastPath & Origin/Referrer Pipeline Benchmark ==="
    metal_json_body =
      '{"billboard_event":{"billboard_id":555,"category":"impression","context_type":"home","article_id":1001}}'
    metal_referrer = "https://www.google.com/search?q=ruby+rust+magnus"
    pv_sample = PageView.new(referrer: metal_referrer)
    origin_harness = Class.new do
      include ValidRequest

      def request
        @request ||= Struct.new(:referer, :origin, :base_url, :host, :port).new(
          "https://dev.to/ben/post",
          "https://dev.to",
          "https://dev.to",
          "dev.to",
          443,
        )
      end
    end.new

    legacy_phase2_pipeline = lambda do
      origin_harness.__send__(:legacy_valid_request_origin?)
      pv_sample.__send__(:legacy_extract_domain_and_path)
      parsed_json = JSON.parse(metal_json_body)["billboard_event"]
      BillboardEvent.__send__(
        :legacy_create_with_async_commit_sql,
        {
          billboard: metal_billboard,
          category: parsed_json["category"],
          context_type: parsed_json["context_type"],
          user_id: 42,
          article_id: parsed_json["article_id"],
          geolocation: "US-NY",
          user_agent: "Mozilla/5.0"
        },
        now: metal_now,
      )
    end

    native_phase2_pipeline = lambda do
      ForemNative.match_metal_telemetry_route("POST", "/bb_tabulations")
      origin_harness.__send__(:evaluate_request_origin)
      pv_sample.__send__(:extract_domain_and_path)
      ForemNative.billboard_event_create_from_json_sql(
        metal_json_body, 42, "US-NY", "Mozilla/5.0", false, metal_now
      )
    end

    phase2_ruby_mem = MemoryProfiler.report { 10.times { legacy_phase2_pipeline.call } }
    phase2_rust_mem = MemoryProfiler.report { 10.times { native_phase2_pipeline.call } }
    puts "Phase 2 Metal FastPath Ruby Legacy allocations (10 runs): " \
         "#{phase2_ruby_mem.total_allocated} objects (#{phase2_ruby_mem.total_allocated_memsize} bytes)"
    puts "Phase 2 Metal FastPath Rust Magnus allocations (10 runs): " \
         "#{phase2_rust_mem.total_allocated} objects (#{phase2_rust_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (Phase 2 Metal Origin + Referrer + JSON SQL)") { legacy_phase2_pipeline.call }
      x.report("Rust Magnus (Phase 2 Metal Origin + Referrer + JSON SQL)") { native_phase2_pipeline.call }
      x.compare!
    end

    puts "\n=== Tier 1 Metal FastPath: GA4 Fallback JSON + FeedEvents Batch Validation Benchmark ==="
    ga_json_body = JSON.generate(
      {
        "path" => "/ben/rewriting-rails-hot-paths-in-rust-42",
        "user_language" => "en-US",
        "referrer" => "https://www.google.com/search?q=forem+rust+magnus",
        "user_agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
        "viewport_size" => "900x1440",
        "screen_resolution" => "1080x1920",
        "document_title" => "Rewriting Rails Hot Paths in Rust - DEV Community",
        "document_encoding" => "UTF-8",
        "document_path" => "/ben/rewriting-rails-hot-paths-in-rust-42"
      },
    )
    feed_batch = Array.new(20) do |idx|
      {
        "article_id" => 10_000 + idx,
        "article_position" => idx + 1,
        "category" => idx.even? ? "impression" : "click",
        "context_type" => "home",
        "user_id" => 42,
        "feed_config_id" => 7,
        "event_id" => format("550e8400-e29b-41d4-a716-44665544%04x", idx)
      }
    end
    bulk_upsert_bench = FeedEvents::BulkUpsert.new(feed_batch)

    legacy_tier1_pipeline = lambda do
      parsed = JSON.parse(ga_json_body)
      ref = parsed["referrer"]
      {
        "page_title" => parsed["document_title"],
        "page_location" => parsed["document_path"],
        "page_path" => parsed["path"],
        "user_id" => 42,
        "user_language" => parsed["user_language"],
        "referrer" => ref && !ref.start_with?("https://dev.to") ? ref : nil,
        "user_agent" => parsed["user_agent"],
        "viewport_size" => parsed["viewport_size"],
        "screen_resolution" => parsed["screen_resolution"],
        "document_encoding" => parsed["document_encoding"],
        "data_source" => "web"
      }
      bulk_upsert_bench.__send__(:legacy_valid_events, feed_batch).map do |event|
        {
          article_position: event[:article_position],
          category: event[:category],
          context_type: event[:context_type],
          article_id: event[:article_id],
          user_id: event[:user_id],
          feed_config_id: event[:feed_config_id],
          counts_for: event[:counts_for],
          event_id: event[:event_id]
        }
      end
    end

    native_tier1_pipeline = lambda do
      ForemNative.match_metal_telemetry_route("POST", "/fallback_activity_recorder")
      ForemNative.match_metal_telemetry_route("POST", "/feed_events")
      ForemNative.match_metal_telemetry_route("POST", "/feed_config_visits")
      ForemNative.extract_ga_event_params(ga_json_body, "https://dev.to", 42)
      ForemNative.validate_and_normalize_feed_events(feed_batch)
    end

    tier1_ruby_mem = MemoryProfiler.report { 10.times { legacy_tier1_pipeline.call } }
    tier1_rust_mem = MemoryProfiler.report { 10.times { native_tier1_pipeline.call } }
    puts "Tier 1 Metal FastPath Ruby Legacy allocations (10 runs): " \
         "#{tier1_ruby_mem.total_allocated} objects (#{tier1_ruby_mem.total_allocated_memsize} bytes)"
    puts "Tier 1 Metal FastPath Rust Magnus allocations (10 runs): " \
         "#{tier1_rust_mem.total_allocated} objects (#{tier1_rust_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (GA4 JSON + 20x FeedEvent.new.valid?)") { legacy_tier1_pipeline.call }
      x.report("Rust Magnus (GA4 JSON + 20x FeedEvent batch kernel)") { native_tier1_pipeline.call }
      x.compare!
    end

    puts "\n=== Tier 2 AuthPass + AsyncInfo + BulkFollow Pipeline Benchmark ==="
    jwt_secret = Rails.application.secret_key_base
    jwt_exp = 1_793_727_000
    encoded_real_csrf = Base64.urlsafe_encode64("R" * 32, padding: false)
    csrf_pad = "P" * 32
    sample_origin = "https://Blog.MyOrg.com:8443/auth_pass/iframe?passed_domain=test"
    sample_user_json = {
      id: 42,
      name: "Ben Halpern",
      username: "ben",
      trusted: true,
      admin: true
    }.to_json
    follow_ids = (1..25).to_a
    follow_fwd = Array.new(25, &:even?)
    follow_rev = Array.new(25) { |idx| (idx % 3).zero? }
    auth_pass_ctrl = AuthPassController.new
    follows_ctrl = FollowsController.new

    legacy_tier2_pipeline = lambda do
      t = JWT.encode({ user_id: 42, exp: jwt_exp }, jwt_secret)
      raw_real = Base64.urlsafe_decode64(encoded_real_csrf)
      global_tok = OpenSSL::HMAC.digest(OpenSSL::Digest.new("SHA256"), raw_real, "!real_csrf_token")
      xored = csrf_pad.bytes.zip(global_tok.bytes).map { |a, b| (a ^ b).chr }.join
      masked = Base64.urlsafe_encode64(csrf_pad + xored, padding: false)
      orig = auth_pass_ctrl.__send__(:legacy_parse_origin_host_and_csp, sample_origin)
      base_json = {
        broadcast: nil,
        param: :authenticity_token,
        token: masked,
        user: sample_user_json,
        client_geolocation: "US-NY",
        default_email_optin_allowed: true,
        creator: true
      }.to_json
      follow_json = follows_ctrl
        .__send__(:legacy_resolve_bulk_follow, 1, true, follow_ids, follow_fwd, follow_rev)
        .to_json
      [t, orig, base_json, follow_json]
    end

    native_tier2_pipeline = lambda do
      t = ForemNative.encode_hs256_jwt(42, jwt_exp, jwt_secret)
      masked = ForemNative.mask_authenticity_token(encoded_real_csrf, csrf_pad)
      orig = ForemNative.parse_auth_pass_origin(sample_origin)
      base_json = ForemNative.build_base_data_json(
        broadcast: nil,
        param: "authenticity_token",
        token: masked,
        user: sample_user_json,
        client_geolocation: "US-NY",
        default_email_optin_allowed: true,
        creator: true,
      )
      follow_json = ForemNative.resolve_bulk_follow_json(1, true, follow_ids, follow_fwd, follow_rev)
      [t, orig, base_json, follow_json]
    end

    raise "Tier 2 pipeline output mismatch!" unless legacy_tier2_pipeline.call == native_tier2_pipeline.call

    tier2_ruby_mem = MemoryProfiler.report { 100.times { legacy_tier2_pipeline.call } }
    tier2_rust_mem = MemoryProfiler.report { 100.times { native_tier2_pipeline.call } }
    puts "Tier 2 Pipeline Ruby allocations (100 runs): #{tier2_ruby_mem.total_allocated} objects " \
         "(#{tier2_ruby_mem.total_allocated_memsize} bytes)"
    puts "Tier 2 Pipeline Rust allocations (100 runs): #{tier2_rust_mem.total_allocated} objects " \
         "(#{tier2_rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (JWT.encode + CSRF mask + URI.parse + BaseData + 25x BulkFollow)") do
        legacy_tier2_pipeline.call
      end
      x.report("Rust Magnus (JWT.encode + CSRF mask + Origin + BaseData + 25x BulkFollow)") do
        native_tier2_pipeline.call
      end
      x.compare!
    end

    puts "\n=== Tier 3 Billboards (FilteredAdsQuery + Weighted Selection + Geolocation) Benchmark ==="
    sample_ua = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 Chrome/125.0 Mobile Safari/537.36"
    sample_geos = %w[US CA-ON CA-QC GB DE FR]
    sample_tags = %w[javascript webdev beginners programming tutorial react python ai]
    sample_roles = %w[trusted tag_moderator base_subscriber]
    sample_base_sql = 'SELECT "display_ads".* FROM "display_ads" WHERE "display_ads"."approved" = TRUE'

    legacy_tier3_pipeline = lambda do
      geo_cov = Geolocation.__send__(:legacy_code_covered_by?, "ca-on", sample_geos)
      country = "US-NY".split("-").first
      country = nil unless country&.match?(/\A[A-Z]{2}\z/)
      rel_sql = Billboards::FilteredAdsQuery.new(
        area: "feed_first",
        user_signed_in: true,
        user_id: 42,
        user_tags: sample_tags,
        role_names: sample_roles,
        user_agent: sample_ua,
        cookies_allowed: true,
        subforem_id: 1,
      ).__send__(:legacy_call).to_sql
      weighted_sql = ActiveRecord::Base.sanitize_sql_array(
        [
          "WITH base AS (#{sample_base_sql}), weighted AS (SELECT id FROM base) SELECT * FROM base WHERE 1 >= ?",
          0.42,
        ],
      )
      [geo_cov, country, rel_sql, weighted_sql]
    end

    native_tier3_pipeline = lambda do
      geo_cov = ForemNative.geolocation_code_covered_by?("ca-on", sample_geos)
      country = ForemNative.extract_viewer_country("US-NY")
      rel_sql = Billboards::FilteredAdsQuery.new(
        area: "feed_first",
        user_signed_in: true,
        user_id: 42,
        user_tags: sample_tags,
        role_names: sample_roles,
        user_agent: sample_ua,
        cookies_allowed: true,
        subforem_id: 1,
      ).call.to_sql
      weighted_sql = ForemNative.build_billboard_weighted_random_sql(sample_base_sql, 99, 1000, 0.42)
      [geo_cov, country, rel_sql, weighted_sql]
    end

    tier3_ruby_mem = MemoryProfiler.report { 100.times { legacy_tier3_pipeline.call } }
    tier3_rust_mem = MemoryProfiler.report { 100.times { native_tier3_pipeline.call } }
    puts "Tier 3 Pipeline Ruby allocations (100 runs): #{tier3_ruby_mem.total_allocated} objects " \
         "(#{tier3_ruby_mem.total_allocated_memsize} bytes)"
    puts "Tier 3 Pipeline Rust allocations (100 runs): #{tier3_rust_mem.total_allocated} objects " \
         "(#{tier3_rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (18x Relation#where/#or + Geolocation + UA regex)") { legacy_tier3_pipeline.call }
      x.report("Rust Magnus (Single-pass FilteredAdsQuery + Geolocation + UA)") { native_tier3_pipeline.call }
      x.compare!
    end
  end

  desc "Compare Markdown extractors and tag cleanup with their legacy Ruby calculations"
  task benchmark_extractors: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    markdown = <<~MD * 30
      A paragraph with [a link](https://example.com/page).
      {% user synthetic_user %}
      {% embed https://example.com/post extra %}
      Inline `https://example.com/ignored` and fenced code:
      ```ruby
      {% tag ignored %}
      ```
      ![alt](https://example.com/image.png)
      <img src="https://example.com/photo.jpg">
    MD
    excluded = "https://synthetic-bucket.s3.amazonaws.com"
    tags = "Ruby, Rails, w o r d, Optimización, Καλημέρα, Français"
    cases = {
      extract_liquid_embed_tags: [
        -> { LiquidEmbedExtractor.legacy_extract_tags(markdown) },
        -> { ForemNative.extract_liquid_embed_tags(markdown) },
      ],
      extract_markdown_webpage_urls: [
        -> { WebpageExtractor.__send__(:legacy_extract, markdown) },
        -> { ForemNative.extract_markdown_webpage_urls(markdown) },
      ],
      extract_markdown_and_html_image_urls: [
        -> { Articles::EnrichImageAttributes.__send__(:legacy_extract_image_urls, markdown, excluded) },
        -> { ForemNative.extract_markdown_and_html_image_urls(markdown, excluded) },
      ],
      clean_tag_list: [
        -> { ActsAsTaggableOn::TagParser.new(tags).__send__(:legacy_clean, tags) },
        -> { ForemNative.clean_tag_list(tags) },
      ]
    }

    puts "\n=== Markdown Extractors (#{markdown.bytesize} bytes) and Tag Cleanup ==="
    cases.each do |name, (legacy, native)|
      raise "#{name} differs from Ruby" unless legacy.call == native.call

      [[:Ruby, legacy], [:Rust, native]].each do |label, calculation|
        memory = MemoryProfiler.report { 100.times { calculation.call } }
        puts "#{name} #{label} allocations (100 runs): " \
             "#{memory.total_allocated} objects (#{memory.total_allocated_memsize} bytes)"
      end
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("#{name} Ruby", &legacy)
        x.report("#{name} Rust", &native)
        x.compare!
      end
    end
  end

  desc "Benchmark Comment-Tree HTML Renderer (50-comment nested discussion tree)"
  task benchmark_comment_tree: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    URL.define_singleton_method(:protocol) { "https://" }
    URL.define_singleton_method(:domain) { |*| "dev.to" }
    URL.define_singleton_method(:dev_port) { nil }
    InlineSvg::IdGenerator::Randomness.define_singleton_method(:call) { "fixed" }

    controller = ArticlesController.new
    controller.request = ActionDispatch::TestRequest.create
    controller.response = ActionDispatch::TestResponse.new
    view = controller.view_context
    view.define_singleton_method(:user_signed_in?) { false }

    now = Time.current
    users = Array.new(8) do |i|
      u = User.new(
        id: 100 + i,
        name: "Developer #{i} & Co",
        username: "dev_user_#{i}",
        email: "dev#{i}@example.com",
        created_at: now - (i + 1).years,
      )
      u.setting = Users::Setting.new(
        brand_color1: i.even? ? "#234567" : "",
        display_email_on_profile: i.zero?,
      )
      u.profile = Profile.new(
        summary: "Building high-throughput systems with Ruby & Rust (##{i})",
        location: i.even? ? "New York, NY" : "",
        data: {},
      )
      u.define_singleton_method(:cached_base_subscriber?) { i == 1 }
      u.define_singleton_method(:cached_community_leader?) { i == 2 }
      u.define_singleton_method(:profile_image_url_for) do |length: 50|
        "https://dev.to/uploads/user/#{id}_#{length}.png"
      end
      u
    end

    article = Article.new(
      id: 5000,
      user_id: users.first.id,
      slug: "rust-comment-tree-renderer-5000",
      path: "/dev_user_0/rust-comment-tree-renderer-5000",
      cached_tag_list: "rust, ruby, performance",
    )
    article.user = users.first
    article.association(:organization).loaded!

    build_comment = lambda do |id, user, ancestry, score: 5, reactions: 2, edited: false, ai: :not_disclosed|
      c = Comment.new(
        id: id,
        user_id: user.id,
        commentable_id: article.id,
        commentable_type: "Article",
        ancestry: ancestry,
        id_code: id.to_s(26).tr("0-9a-p", "0-9a-p"),
        processed_html: "<p>This is comment ##{id} discussing <code>ForemNative.render_comment_tree</code> " \
                        "and zero-copy Magnus slices.</p>",
        score: score,
        public_reactions_count: reactions,
        created_at: now - id.minutes,
        edited_at: edited ? (now - 1.minute) : nil,
        ai_disclosure_level: ai,
      )
      c.user = user
      c.association(:commentable).target = article
      c
    end

    tree = {}
    comment_id = 1000
    10.times do |root_idx|
      root = build_comment.call(
        comment_id += 1,
        users[root_idx % users.size],
        nil,
        score: 15,
        reactions: root_idx % 4,
        ai: (root_idx.zero? ? :some_ai : :not_disclosed),
      )
      c1_map = {}
      tree[root] = c1_map

      2.times do |c1_idx|
        c1 = build_comment.call(
          comment_id += 1,
          users[(root_idx + c1_idx + 1) % users.size],
          root.id.to_s,
          edited: c1_idx.odd?,
        )
        c2_map = {}
        c1_map[c1] = c2_map

        c2 = build_comment.call(
          comment_id += 1,
          users[(root_idx + c1_idx + 2) % users.size],
          "#{root.id}/#{c1.id}",
        )
        c2_map[c2] = {}
      end
    end

    view.instance_variable_set(:@article, article)
    view.instance_variable_set(:@discussion_lock, false)
    view.instance_variable_set(:@root_comment, nil)
    view.instance_variable_set(:@comments_to_show_count, 50)

    legacy_run = lambda do
      view.instance_variable_set(:@current_comment_index, 0)
      view.instance_variable_set(:@shown_billboard, false)
      view.__send__(:legacy_nested_comments, tree: tree, commentable: article, is_view_root: true, is_admin: false)
    end

    native_run = lambda do
      view.instance_variable_set(:@current_comment_index, 0)
      view.instance_variable_set(:@shown_billboard, false)
      view.__send__(:native_nested_comments, tree: tree, commentable: article, is_view_root: true, is_admin: false)
    end

    # Warm up static icon/translation context and verify parity before profiling
    legacy_sample = legacy_run.call
    native_sample = native_run.call
    raise "Comment tree benchmark parity failure (native returned nil)" if native_sample.nil?
    raise "Comment tree benchmark parity failure (HTML mismatch)" unless native_sample == legacy_sample

    puts "\n=== Comment-Tree HTML Renderer (50 nested comments across 10 threads, #{native_sample.bytesize} bytes) ==="

    ruby_mem = MemoryProfiler.report { legacy_run.call }
    rust_mem = MemoryProfiler.report { native_run.call }
    puts "nested_comments (50 comments) Ruby Legacy allocations (1 render): " \
         "#{ruby_mem.total_allocated} objects (#{ruby_mem.total_allocated_memsize} bytes)"
    puts "nested_comments (50 comments) Rust Magnus allocations (1 render): " \
         "#{rust_mem.total_allocated} objects (#{rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (50-comment ERB partial tree)") { legacy_run.call }
      x.report("Rust Magnus (ForemNative.render_comment_tree)") { native_run.call }
      x.compare!
    end
  end

  desc "Benchmark Story-Card & Tag-Pill HTML rendering engine (60-story feed + tag links)"
  task benchmark_story_cards: :environment do
    unless ForemNative::Native.respond_to?(:render_story_cards) && ForemNative::Native.respond_to?(:render_tag_link)
      raise "Missing native story_card symbols; rebuild with " \
            "`bundle exec rake forem_native:compile` before benchmarking"
    end

    require "benchmark/ips"
    require "memory_profiler"

    InlineSvg::IdGenerator::Randomness.define_singleton_method(:call) { "benchfixed" }
    Settings::General.define_singleton_method(:app_domain) { "dev.local" } if Settings::General.app_domain.blank?

    controller = StoriesController.new
    controller.request = ActionDispatch::TestRequest.create
    controller.response = ActionDispatch::TestResponse.new
    view = controller.view_context
    view.define_singleton_method(:user_signed_in?) { true }
    view.define_singleton_method(:feed_style_preference) { "basic" }

    tag_defs = [
      ["javascript", "#f7df1e", "#000000"],
      ["webdev", "#562765", "#ffffff"],
      ["beginners", "#008335", "#ffffff"],
      ["programming", "#890606", "#ffffff"],
      ["tutorial", "#FEFFA5", "#b30047"],
      ["ai", "#F59E0B", "#000000"],
      ["rust", "#dea584", "#000000"],
      ["ruby", "#cc342d", "#ffffff"],
      ["discuss", "#1ad643", "#ffffff"],
      ["devops", "#06b900", "#ffffff"],
    ]
    preloaded_colors = view.__send__(:preloaded_tag_colors)
    tag_defs.each do |t_name, bg_hex, text_hex|
      preloaded_colors[t_name] = { background: bg_hex, color: text_hex }
    end
    tag_names_only = tag_defs.map(&:first)

    legacy_tag_batch = lambda do
      tag_names_only.each do |t_name|
        view.__send__(:legacy_render_tag_link, t_name, filled: false, monochrome: true)
      end
    end
    native_tag_batch = lambda do
      tag_names_only.each do |t_name|
        view.__send__(:native_render_tag_link, t_name, filled: false, monochrome: true)
      end
    end

    tag_names_only.each do |t_name|
      l_pill = view.__send__(:legacy_render_tag_link, t_name, filled: false, monochrome: true)
      n_pill = view.__send__(:native_render_tag_link, t_name, filled: false, monochrome: true)
      raise "render_tag_link benchmark parity failure for #{t_name}" unless n_pill == l_pill
    end

    puts "\n=== Tag-Pill HTML Renderer (`ApplicationHelper#render_tag_link`, 10 pills per call) ==="
    tag_ruby_mem = MemoryProfiler.report { legacy_tag_batch.call }
    tag_rust_mem = MemoryProfiler.report { native_tag_batch.call }
    puts "render_tag_link (10 pills) Ruby Legacy allocations: " \
         "#{tag_ruby_mem.total_allocated} objects (#{tag_ruby_mem.total_allocated_memsize} bytes)"
    puts "render_tag_link (10 pills) Rust Magnus allocations: " \
         "#{tag_rust_mem.total_allocated} objects (#{tag_rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (10x link_to + Color::CompareHex)") { legacy_tag_batch.call }
      x.report("Rust Magnus (10x ForemNative.render_tag_link)") { native_tag_batch.call }
      x.compare!
    end

    now = Time.utc(2026, 11, 10, 15, 0, 0)
    cached_users = (0...15).map do |i|
      Articles::CachedEntity.new(
        "Author #{i} \"Systems\" & Co",
        "author_#{i}",
        "author_#{i}",
        "https://dev.to/uploads/user/avatar_#{i}_90.png",
        "https://dev.to/uploads/user/avatar_#{i}.png",
        (i % 4).zero?,
        (i % 7).zero?,
      )
    end
    cached_orgs = (0...4).map do |i|
      Articles::CachedEntity.new(
        "Org #{i} & <Team>",
        "org_slug_#{i}",
        "org_slug_#{i}",
        "https://dev.to/uploads/org/logo_#{i}_90.png",
        "https://dev.to/uploads/org/logo_#{i}.png",
        false,
        false,
      )
    end

    stories = (0...60).map do |idx|
      tags_slice = (0...4).map { |k| tag_names_only[(idx + k) % tag_names_only.size] }.uniq
      has_org = (idx % 3).zero?
      art = Article.new(
        id: 10_000 + idx,
        user_id: 200 + (idx % cached_users.size),
        organization_id: has_org ? (500 + (idx % cached_orgs.size)) : nil,
        title: "High-Throughput Rust View Rendering ##{idx}: Zero-Copy Slices & Safety",
        slug: "high-throughput-rust-view-rendering-#{idx}-#{10_000 + idx}",
        path: "/author_#{idx % cached_users.size}/high-throughput-rust-view-rendering-#{idx}-#{10_000 + idx}",
        type_of: (idx % 15 == 14 ? "status" : "full_post"),
        published: true,
        published_at: now - (idx * 25).minutes,
        main_image: idx.zero? ? "https://s3.amazonaws.com/bucket/featured-cover.png" : nil,
        main_image_height: 420,
        main_image_background_hex_color: "#2b3a4a",
        cached_tag_list: tags_slice.join(", "),
        public_reactions_count: idx % 5,
        comments_count: idx % 8,
        reading_time: 1 + (idx % 9),
        favorited_by_user_id: (idx % 10).zero? ? 999 : nil,
      )
      art.cached_user = cached_users[idx % cached_users.size]
      art.cached_organization = has_org ? cached_orgs[idx % cached_orgs.size] : nil
      art.processed_html = "<p>Quick status update ##{idx} from production.</p>" if art.type_of == "status"
      art.association(:context_notes).target = []
      art.association(:organization).loaded!
      art.instance_variable_set(
        :@preloaded_reaction_counts_for_reactable,
        if art.public_reactions_count.positive?
          [{ category: "like", count: art.public_reactions_count }, { category: "unicorn", count: 1 }]
        else
          []
        end,
      )
      art.decorate
    end

    viewer = User.new(id: 99_999, username: "viewer_user", name: "Viewer")
    view.instance_variable_set(:@user, viewer)
    RequestStore.store[:user_signed_in] = true

    featured_fn = ->(s) { s.id == 10_000 }
    legacy_feed_run = lambda do
      view.__send__(:legacy_render_story_cards, stories, featured_for: featured_fn, is_home_feed: true)
    end
    native_feed_run = lambda do
      view.__send__(:native_render_story_cards, stories, featured_for: featured_fn, is_home_feed: true)
    end

    legacy_feed_html = legacy_feed_run.call
    native_feed_html = native_feed_run.call
    raise "Story cards benchmark parity failure (native returned nil)" if native_feed_html.nil?
    raise "Story cards benchmark parity failure (HTML mismatch)" unless native_feed_html == legacy_feed_html

    puts "\n=== Story-Card Feed HTML Renderer (60-story feed + ~224 tag pills, #{native_feed_html.bytesize} bytes) ==="
    feed_ruby_mem = MemoryProfiler.report { legacy_feed_run.call }
    feed_rust_mem = MemoryProfiler.report { native_feed_run.call }
    puts "render_story_cards (60 stories) Ruby Legacy allocations (1 render): " \
         "#{feed_ruby_mem.total_allocated} objects (#{feed_ruby_mem.total_allocated_memsize} bytes)"
    puts "render_story_cards (60 stories) Rust Magnus allocations (1 render): " \
         "#{feed_rust_mem.total_allocated} objects (#{feed_rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (60x articles/_single_story ERB)") { legacy_feed_run.call }
      x.report("Rust Magnus (ForemNative.render_story_cards)") { native_feed_run.call }
      x.compare!
    end
  end

  desc "Benchmark pure-Rust image manipulation & avatar rendering kernels (forem_core::image_ops & avatar)"
  task benchmark_image_ops: :environment do
    require "benchmark/ips"
    require "exifr/jpeg"
    require "memory_profiler"
    require "open3"
    require "tempfile"

    avatar_traits = Images::ProfileImageGenerator.__send__(:select_traits, Random.new(42))
    gif_bytes = Rails.root.join("spec/fixtures/files/high_frame_count.gif").binread
    gps_jpg_path = Rails.root.join("spec/fixtures/files/image_gps_data.jpg").to_s
    gps_jpg_bytes = File.binread(gps_jpg_path)
    png_path = Rails.root.join("spec/fixtures/files/800x600.png").to_s
    png_bytes = File.binread(png_path)
    svg_path = Rails.root.join("app/assets/images/forem-icon.svg").to_s
    svg_bytes = File.binread(svg_path)
    social_template_path = Rails.root.join("app/assets/images/social_template.png").to_s
    social_template_bytes = File.binread(social_template_path)
    svg_font_path = BaseUploader::DEFAULT_SVG_FONT_PATH

    # Benchmark-only pure-Ruby legacy reference oracles for container inspection & JPEG EXIF stripping
    legacy_gif_inspect = lambda do |bytes|
      pos = 13
      packed = bytes.getbyte(10)
      pos += 3 * (1 << ((packed & 0x07) + 1)) if (packed & 0x80) != 0
      frames = 0
      len = bytes.bytesize
      while pos < len
        introducer = bytes.getbyte(pos)
        pos += 1
        case introducer
        when 0x3B then break
        when 0x21
          pos += 1
          while pos < len && (sub_len = bytes.getbyte(pos)).positive?
            pos += 1 + sub_len
          end
          pos += 1
        when 0x2C
          frames += 1
          local_packed = bytes.getbyte(pos + 8)
          pos += 9
          pos += 3 * (1 << ((local_packed & 0x07) + 1)) if local_packed && (local_packed & 0x80) != 0
          pos += 1
          while pos < len && (sub_len = bytes.getbyte(pos)).positive?
            pos += 1 + sub_len
          end
          pos += 1
        else
          break
        end
      end
      frames
    end

    legacy_jpeg_strip = lambda do |bytes|
      io = StringIO.new(bytes)
      _orient = EXIFR::JPEG.new(io).orientation&.to_i || 1
      out = +"\xFF\xD8".b
      pos = 2
      len = bytes.bytesize
      while pos + 1 < len && bytes.getbyte(pos) == 0xFF
        marker = bytes.getbyte(pos + 1)
        pos += 2
        next if marker == 0xFF

        if marker == 0xD9
          out << "\xFF\xD9".b
          break
        end
        if marker == 0xDA
          out << "\xFF\xDA".b << bytes.byteslice(pos, len - pos)
          break
        end
        seg_len = bytes.byteslice(pos, 2).unpack1("n")
        drop = (0xE1..0xEF).cover?(marker) || marker == 0xFE
        out << "\xFF".b << [marker].pack("C") << bytes.byteslice(pos, seg_len) unless drop
        pos += seg_len
      end
      out
    end

    puts "\n=== Paired Ruby Reference vs. Rust Magnus (`forem_core::image_ops`) ==="
    [
      [
        "GIF Frame Inspection (high_frame_count.gif)",
        -> { legacy_gif_inspect.call(gif_bytes) },
        -> { ForemNative.image_inspect(gif_bytes)[:frame_count] },
      ],
      [
        "JPEG EXIF Inspection + Strip (image_gps_data.jpg)",
        -> { legacy_jpeg_strip.call(gps_jpg_bytes) },
        -> { ForemNative.image_strip_and_auto_orient(gps_jpg_bytes) },
      ],
    ].each do |title, ruby_fn, rust_fn|
      ruby_fn.call
      rust_fn.call
      ruby_mem = MemoryProfiler.report { 10.times { ruby_fn.call } }
      rust_mem = MemoryProfiler.report { 10.times { rust_fn.call } }
      puts "\n-- #{title} --"
      puts "Ruby Legacy allocations (10 calls): #{ruby_mem.total_allocated} objects " \
           "(#{ruby_mem.total_allocated_memsize} bytes)"
      puts "Rust Magnus allocations (10 calls): #{rust_mem.total_allocated} objects " \
           "(#{rust_mem.total_allocated_memsize} bytes)"
      Benchmark.ips do |x|
        x.config(time: 1.5, warmup: 0.5)
        x.report("Ruby Legacy (#{title})") { ruby_fn.call }
        x.report("Rust Magnus (#{title})") { rust_fn.call }
        x.compare!
      end
    end

    # Optional paired ImageMagick CLI subprocess comparison when `magick` or `convert` is installed locally
    im_cmd = if system("magick", "-version", out: File::NULL, err: File::NULL)
               ["magick"]
             elsif system("convert", "-version", out: File::NULL, err: File::NULL)
               ["convert"]
             end
    if im_cmd
      puts "\n=== Paired ImageMagick CLI Subprocess vs. Rust Magnus (`resize_to_fill`) ==="
      im_resize_fn = lambda do
        Tempfile.create(["im_bench", ".png"]) do |tmp|
          system(*im_cmd, png_path, "-resize", "128x128^", "-gravity", "Center", "-extent", "128x128", tmp.path,
                 out: File::NULL, err: File::NULL)
          File.binread(tmp.path)
        end
      end
      rust_resize_fn = -> { ForemNative.image_resize_to_fill(png_bytes, 128, 128) }
      im_mem = MemoryProfiler.report { 5.times { im_resize_fn.call } }
      rust_mem = MemoryProfiler.report { 5.times { rust_resize_fn.call } }
      puts "ImageMagick CLI allocations (5 calls): #{im_mem.total_allocated} objects " \
           "(#{im_mem.total_allocated_memsize} bytes)"
      puts "Rust Magnus allocations     (5 calls): #{rust_mem.total_allocated} objects " \
           "(#{rust_mem.total_allocated_memsize} bytes)"
      Benchmark.ips do |x|
        x.config(time: 1.5, warmup: 0.5)
        x.report("ImageMagick CLI (800x600 -> 128x128)") { im_resize_fn.call }
        x.report("Rust Magnus     (800x600 -> 128x128)") { rust_resize_fn.call }
        x.compare!
      end
    end

    ops = {
      "render_profile_image_png (400x400 mascot)" =>
        -> { ForemNative.render_profile_image_png(avatar_traits) },
      "image_resize_to_fill (800x600 -> 128x128 PNG)" =>
        -> { ForemNative.image_resize_to_fill(png_bytes, 128, 128) },
      "image_convert_to_png (SVG -> PNG)" =>
        -> { ForemNative.image_convert_to_png(svg_bytes, font_path: svg_font_path, reject_blank: true) },
      "subforem_social_image_png (1000x500 composite)" =>
        -> { ForemNative.subforem_social_image_png(png_bytes, social_template_bytes, custom_background: false) }
    }

    puts "\n=== Pure-Rust Image Manipulation & Avatar Rendering (`forem_core::image_ops` & `avatar`) ==="
    ops.each do |label, fn|
      fn.call # warm up
      mem = MemoryProfiler.report { 10.times { fn.call } }
      puts "#{label} Rust Magnus allocations (10 calls): " \
           "#{mem.total_allocated} objects (#{mem.total_allocated_memsize} bytes)"
    end

    Benchmark.ips do |x|
      x.config(time: 1.5, warmup: 0.5)
      ops.each { |label, fn| x.report(label, &fn) }
    end
  end

  desc "Benchmark fused rendered-HTML postprocessing (ForemNative.postprocess_rendered_html vs legacy DOM chain)"
  task benchmark_html_postprocess: :environment do
    unless ForemNative::Native.respond_to?(:postprocess_rendered_html)
      raise "Missing postprocess_rendered_html; rebuild with `bundle exec rake forem_native:compile` first"
    end

    require "benchmark/ips"
    require "memory_profiler"

    app_domain = Settings::General.app_domain
    base_url = "#{ApplicationConfig['APP_PROTOCOL']}#{app_domain}"
    md_parser = MarkdownProcessor::Parser.new("")
    action_html = Html::Parser.new("").fullscreen_action_html

    sample_html = <<~HTML * 6
      <p>Hello :joy: <a href="https://github.com/forem">GitHub</a> and <a href="https://#{app_domain}/home">Home</a></p>
      <ul>
      <li>First<br>line</li>
      <li>Second</li>
      </ul>
      <p><video src="https://example.com/clip.mp4"></video></p>
      <div class="highlight"><pre class="highlight ruby"><code>puts ":smile:"
      <span class="p">{</span><span class="o">----%</span> <span class="nt">raw</span> <span class="o">%----</span><span class="p">}</span>
      </code></pre></div>
      <table>
      <thead>
      <tr>
      <th>Col</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>Cell</td>
      </tr>
      </tbody>
      </table>
      <p></p>
    HTML

    legacy_postprocess = lambda do
      linked = md_parser.__send__(:legacy_add_target_blank_to_outbound_links, sample_html, app_domain)
      lp = Html::Parser.new(linked)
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
      lp.html
    end

    native_postprocess = lambda do
      ForemNative.postprocess_rendered_html(
        sample_html,
        app_domain: app_domain,
        fullscreen_action_html: action_html,
        existing_usernames: [],
        base_url: base_url,
        run_target_blank: true,
        normalize_document: true,
      )
    end

    legacy_out = legacy_postprocess.call
    native_out = native_postprocess.call
    raise "postprocess_rendered_html parity failure" unless native_out == legacy_out

    puts "\n=== Rendered-HTML Post-Processing Pipeline (#{sample_html.bytesize} bytes) ==="
    ruby_mem = MemoryProfiler.report { 10.times { legacy_postprocess.call } }
    rust_mem = MemoryProfiler.report { 10.times { native_postprocess.call } }
    puts "postprocess_rendered_html Ruby Legacy allocations (10 runs): " \
         "#{ruby_mem.total_allocated} objects (#{ruby_mem.total_allocated_memsize} bytes)"
    puts "postprocess_rendered_html Rust Magnus allocations (10 runs): " \
         "#{rust_mem.total_allocated} objects (#{rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (Nokogiri DOM chain)") { legacy_postprocess.call }
      x.report("Rust Magnus (ForemNative.postprocess_rendered_html)") { native_postprocess.call }
      x.compare!
    end
  end

  desc "Benchmark transcript redaction metadata aggregation (ForemNative vs legacy Ruby)"
  task benchmark_redaction_metadata: :environment do
    unless ForemNative::Native.respond_to?(:aggregate_transcript_redactions)
      raise "Missing aggregate_transcript_redactions; rebuild with `bundle exec rake forem_native:compile` first"
    end

    require "benchmark/ips"
    require "memory_profiler"

    scrubber = AgentSessionParsers::SensitiveDataScrubber
    server_redactions = [scrubber::Redaction.new(pattern_name: "GitHub Token", match_count: 1)]

    legacy_from_messages = lambda do |messages|
      counts = Hash.new(0)
      Array(messages).each do |message|
        Array(message.dig("metadata", "redactions")).each do |redaction|
          name = (redaction["name"] || redaction["pattern_name"]).to_s.strip
          count = (redaction["count"] || redaction["match_count"]).to_i
          counts[name] += count if name.present? && count.positive?
        end
      end
      counts.sort_by { |_, count| -count }
        .map { |name, count| { "name" => name, "count" => count } }
    end
    legacy_report = lambda do |result|
      metadata = result.scrubbed_data.fetch("metadata", {}) || {}
      client_report = metadata["redactions"].presence || legacy_from_messages.call(result.scrubbed_data["messages"])
      metadata.merge(
        "redactions" => AgentSessionParsers::RedactionMetadata.merge(client_report, result.redactions),
      )
    end
    native_report = ->(result) { AgentSessionParsers::RedactionMetadata.for_scrub_result(result) }

    zero_messages = Array.new(50_000) do
      { "role" => "user", "content" => [{ "type" => "text", "text" => "hello" }] }
    end
    sparse_messages = Array.new(10_000) do |i|
      if (i % 16).zero?
        {
          "role" => "user",
          "metadata" => {
            "redactions" => [
              { "name" => "GitHub Token", "count" => 1 },
              { "pattern_name" => "Home Directory", "match_count" => 2 },
            ]
          }
        }
      else
        { "role" => "assistant", "content" => [{ "type" => "text", "text" => "ok" }] }
      end
    end
    dense_messages = Array.new(10_000) do
      {
        "role" => "user",
        "metadata" => {
          "redactions" => [
            { "name" => "GitHub Token", "count" => 1 },
            { "pattern_name" => "Home Directory", "match_count" => 2 },
          ]
        }
      }
    end

    workloads = {
      "Zero (50,000 msgs, no message metadata)" => scrubber::Result.new(
        scrubbed_data: { "messages" => zero_messages, "metadata" => { "redactions" => [] } },
        redactions: [],
      ),
      "Sparse (10,000 msgs, 1/16 redacted + 1 server)" => scrubber::Result.new(
        scrubbed_data: { "messages" => sparse_messages, "metadata" => {} },
        redactions: server_redactions,
      ),
      "Dense (10,000 msgs, all redacted + 1 server)" => scrubber::Result.new(
        scrubbed_data: { "messages" => dense_messages, "metadata" => {} },
        redactions: server_redactions,
      )
    }

    workloads.each do |label, result|
      unless native_report.call(result) == legacy_report.call(result)
        raise "Redaction metadata parity failure (#{label})"
      end

      puts "\n=== Transcript Redaction Metadata [#{label}] ==="
      ruby_mem = MemoryProfiler.report { legacy_report.call(result) }
      rust_mem = MemoryProfiler.report { native_report.call(result) }
      puts "Ruby Legacy allocations (1 run): #{ruby_mem.total_allocated} objects " \
           "(#{ruby_mem.total_allocated_memsize} bytes)"
      puts "Rust Magnus allocations (1 run): #{rust_mem.total_allocated} objects " \
           "(#{rust_mem.total_allocated_memsize} bytes)"

      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby Legacy (#{label})") { legacy_report.call(result) }
        x.report("Rust Magnus (#{label})") { native_report.call(result) }
        x.compare!
      end
    end
  end

  desc "Benchmark API comments tree serialization (throughput and allocations)"
  task benchmark_api_comments: :environment do
    unless ForemNative::Native.respond_to?(:serialize_api_comments_json)
      raise "Missing native api comments symbol; rebuild with `bundle exec rake forem_native:compile` first"
    end

    require "benchmark/ips"
    require "memory_profiler"

    ai_keys = %w[not_disclosed no_ai some_ai fully_autonomous]
    labels = [
      "<p>[deleted]</p>",
      "<p>[hidden by post author]</p>",
      "Not disclosed",
      "No AI used",
      "Some AI used",
      "Fully autonomous",
    ]
    users = Array.new(12) do |idx|
      {
        id: 1_000 + idx,
        name: "Author #{idx}",
        username: "author_#{idx}",
        twitter_username: idx.even? ? "tw_#{idx}" : nil,
        github_username: "gh_#{idx}",
        website_url: idx.even? ? "https://example.com/#{idx}" : nil,
        profile_image: "https://media.dev.to/640/#{idx}.png",
        profile_image_90: "https://media.dev.to/90/#{idx}.png"
      }
    end
    users_flat = users.flat_map do |u|
      [
        u[:id], u[:name], u[:username], u[:twitter_username], u[:github_username],
        u[:website_url], u[:profile_image], u[:profile_image_90]
      ]
    end

    rows = []
    60.times do |idx|
      id = 10_000 + idx
      ancestry = if idx < 10
                   nil
                 else
                   parent = rows[idx - 10]
                   parent[:ancestry] ? "#{parent[:ancestry]}/#{parent[:id]}" : parent[:id].to_s
                 end
      deleted = (idx % 19).zero?
      hidden = !deleted && (idx % 23).zero?
      rows << {
        id: id,
        ancestry: ancestry,
        processed_html: "<p>Comment #{idx} with <strong>HTML</strong> &amp; <a href=\"https://dev.to\">link</a></p>",
        user_idx: deleted || hidden ? -1 : idx % users.size,
        deleted: deleted,
        hidden: hidden,
        created_at_sec: 1_700_000_000 + (idx * 60),
        ai_disclosure_idx: idx % 4
      }
    end
    comments_flat = rows.flat_map do |r|
      [
        r[:id], r[:ancestry], r[:processed_html], r[:user_idx],
        r[:deleted], r[:hidden], r[:created_at_sec], r[:ai_disclosure_idx]
      ]
    end

    legacy_serialize = lambda do
      by_id = rows.index_by { |r| r[:id] }
      children_map = Hash.new { |h, k| h[k] = [] }
      roots = []
      rows.each do |row|
        parent_id = row[:ancestry].present? ? row[:ancestry].split("/").last.to_i : nil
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
          "created_at" => Time.at(row[:created_at_sec]).utc.iso8601,
          "ai_disclosure_level" => ai_keys[ai_idx],
          "ai_disclosure_label" => labels[2 + ai_idx]
        }
        if row[:deleted]
          node["body_html"] = labels[0]
          node["user"] = {}
        elsif row[:hidden]
          node["body_html"] = labels[1]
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
        node["children"] = depth + 1 < 50 ? children_map[row[:id]].map { |c| build_node.call(c, depth + 1) } : []
        node
      end

      payload = roots.map { |root| build_node.call(root, 0) }
      [ActiveSupport::JSON.encode(payload, escape_html_entities: true), included_ids]
    end

    native_serialize = lambda do
      ForemNative.serialize_api_comments_json(
        comments_flat,
        users_flat,
        labels,
        max_depth: 50,
        single_root: false,
        root_offset: 0,
        root_limit: nil,
        escape_html_entities: true,
      )
    end

    raise "API comments benchmark parity failure!" unless native_serialize.call == legacy_serialize.call

    puts "\n=== API Comments Tree Streaming JSON Benchmark (60 nested comments) ==="
    ruby_mem = MemoryProfiler.report { legacy_serialize.call }
    rust_mem = MemoryProfiler.report { native_serialize.call }
    puts "Ruby Legacy allocations (1 run): #{ruby_mem.total_allocated} objects " \
         "(#{ruby_mem.total_allocated_memsize} bytes)"
    puts "Rust Magnus allocations (1 run): #{rust_mem.total_allocated} objects " \
         "(#{rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (60-comment API tree + JSON)") { legacy_serialize.call }
      x.report("Rust Magnus (60-comment API tree + JSON)") { native_serialize.call }
      x.compare!
    end
  end

  desc "Benchmark Api::ArticlesController streaming JSON serialization (index, show, me, search)"
  task benchmark_api_articles: :environment do
    require "addressable/template"
    require "addressable/uri"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    ai_keys = %w[not_disclosed no_ai some_ai fully_autonomous].freeze
    ai_labels = ["Not disclosed", "Human written", "AI assisted", "Fully autonomous"].freeze
    cutoff_time = Time.utc(2026, 3, 1, 0, 0, 0)

    users = Array.new(15) do |u|
      {
        id: 100 + u, name: "Author #{u}", username: "author_#{u}",
        twitter_username: u.even? ? "tw_#{u}" : nil, github_username: "gh_#{u}",
        website_url: u.even? ? "https://example.com/#{u}" : nil,
        profile_image: "https://media2.dev.to/640/#{u}.png",
        profile_image_90: "https://media2.dev.to/90/#{u}.png"
      }
    end
    users_flat = users.flat_map do |u|
      [
        u[:id], u[:name], u[:username], u[:twitter_username], u[:github_username],
        u[:website_url], u[:profile_image], u[:profile_image_90]
      ]
    end

    orgs = Array.new(4) do |o|
      {
        name: "Org #{o}", username: "org_#{o}", slug: "org-#{o}",
        profile_image: "https://media2.dev.to/org640/#{o}.png",
        profile_image_90: "https://media2.dev.to/org90/#{o}.png"
      }
    end
    orgs_flat = orgs.flat_map { |o| [o[:name], o[:username], o[:slug], o[:profile_image], o[:profile_image_90]] }

    flare_tags = [
      { match_name: "discuss", name: "discuss", bg_color_hex: "#71EA8B", text_color_hex: "#FFFFFF" },
      { match_name: "watercooler", name: "watercooler", bg_color_hex: "#D0ECFF", text_color_hex: "#130074" },
    ]
    flare_tags_flat = flare_tags.flat_map { |f| [f[:match_name], f[:name], f[:bg_color_hex], f[:text_color_hex]] }
    base_urls = ["https://dev.to"]
    cfg = [2026, "https://dev.to/assets/default-social.png", 420, "crop", false, 1, "media2.dev.to", "cdn-cgi",
           *ai_labels, true]

    rows = Array.new(30) do |i|
      published_at = Time.at(1_772_409_600 + (i * 3600)).utc
      slug = "rust-native-article-#{i}"
      path = "/author_#{i % 15}/#{slug}"
      {
        id: 50_000 + i, user_idx: i % 15, org_idx: (i % 5).zero? ? i % 4 : -1,
        base_url_idx: 0, url_path: path, collection_id: (i % 4).zero? ? 12 : nil,
        title: "Accelerating Rails & Rust APIs ##{i} <2026>",
        description: "End-to-end streaming JSON serialization benchmark entry #{i}.",
        main_image: "https://img.example.com/cover-#{i}.png", social_image: nil,
        video_thumbnail_url: nil,
        cached_tag_list: (i % 3).zero? ? "ruby, discuss, rust" : "ruby, rails, performance",
        slug: slug, path: path, canonical_url: nil, comments_count: i * 2,
        public_reactions_count: i * 10, reading_time: 5, subforem_id: 1, language: "en",
        published: true, ai_disclosure_idx: i % 4,
        created_at: published_at - 600, edited_at: nil, crossposted_at: nil,
        published_at: published_at, last_comment_at: published_at + 1200
      }
    end
    articles_flat = rows.flat_map do |r|
      [
        r[:id], r[:user_idx], r[:org_idx], r[:base_url_idx], r[:url_path],
        r[:collection_id], r[:title], r[:description], r[:main_image], r[:social_image],
        r[:video_thumbnail_url], r[:cached_tag_list], r[:slug], r[:path], r[:canonical_url],
        r[:comments_count], r[:public_reactions_count], r[:reading_time], r[:subforem_id],
        r[:language], r[:published], r[:ai_disclosure_idx], r[:created_at].tv_sec,
        r[:edited_at]&.tv_sec, r[:crossposted_at]&.tv_sec, r[:published_at].tv_sec,
        r[:last_comment_at].tv_sec, r[:published_at] > cutoff_time
      ]
    end

    cf_template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
    legacy_serialize = lambda do
      entries = rows.map do |r|
        u = users[r[:user_idx]]
        article_url = Addressable::URI.parse(base_urls[r[:base_url_idx]]).join(r[:url_path]).normalize.to_s
        cover_url = cf_template.expand(
          domain: "media2.dev.to", directory: "cdn-cgi",
          options: { width: 1000, height: 420, fit: "cover", gravity: "auto", format: "auto" },
          src: r[:main_image]
        ).to_s
        social_url = cf_template.expand(
          domain: "media2.dev.to", directory: "cdn-cgi",
          options: { width: 1200, height: 627, fit: "cover", gravity: "auto", format: "auto" },
          src: r[:main_image]
        ).to_s
        tag_list = r[:cached_tag_list].split(", ")
        entry = {
          "type_of" => "article", "id" => r[:id], "title" => r[:title], "description" => r[:description],
          "readable_publish_date" => r[:published_at].strftime("%b %-e"), "slug" => r[:slug],
          "path" => r[:path], "url" => article_url, "comments_count" => r[:comments_count],
          "public_reactions_count" => r[:public_reactions_count], "collection_id" => r[:collection_id],
          "published_timestamp" => r[:published_at].iso8601, "language" => r[:language],
          "subforem_id" => r[:subforem_id], "ai_disclosure_level" => ai_keys[r[:ai_disclosure_idx]],
          "ai_disclosure_label" => ai_labels[r[:ai_disclosure_idx]],
          "positive_reactions_count" => r[:public_reactions_count], "cover_image" => cover_url,
          "social_image" => social_url, "canonical_url" => article_url,
          "created_at" => r[:created_at].iso8601, "edited_at" => nil, "crossposted_at" => nil,
          "published_at" => r[:published_at].iso8601, "last_comment_at" => r[:last_comment_at].iso8601,
          "reading_time_minutes" => r[:reading_time], "tag_list" => tag_list, "tags" => r[:cached_tag_list],
          "user" => {
            "name" => u[:name], "username" => u[:username], "twitter_username" => u[:twitter_username],
            "github_username" => u[:github_username], "user_id" => u[:id], "website_url" => u[:website_url],
            "profile_image" => u[:profile_image], "profile_image_90" => u[:profile_image_90]
          }
        }
        if r[:org_idx] >= 0
          o = orgs[r[:org_idx]]
          entry["organization"] = {
            "name" => o[:name], "username" => o[:username], "slug" => o[:slug],
            "profile_image" => o[:profile_image], "profile_image_90" => o[:profile_image_90]
          }
        end
        ft = tag_list.lazy.filter_map { |t| flare_tags.detect { |f| f[:match_name] == t } }.first
        if ft
          entry["flare_tag"] = {
            "name" => ft[:name], "bg_color_hex" => ft[:bg_color_hex], "text_color_hex" => ft[:text_color_hex]
          }
        end
        entry
      end
      ActiveSupport::JSON.encode(entries, escape_html_entities: true)
    end

    native_serialize = lambda do
      ForemNative.serialize_api_articles_json(
        articles_flat, users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
      )
    end

    raise "API articles benchmark parity failure!" unless native_serialize.call == legacy_serialize.call

    puts "\n=== API Articles Index Streaming JSON Benchmark (30 articles, serializer-only on prepared fixtures) ==="
    puts "Note: Excludes controller queries, payload construction, profile-image lookup, and fallback."
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust heap allocations)."
    ruby_mem = MemoryProfiler.report { legacy_serialize.call }
    rust_mem = MemoryProfiler.report { native_serialize.call }
    puts "Ruby Legacy Ruby-heap allocations (1 run): #{ruby_mem.total_allocated} objects " \
         "(#{ruby_mem.total_allocated_memsize} bytes)"
    puts "Rust Magnus Ruby-heap allocations (1 run): #{rust_mem.total_allocated} objects " \
         "(#{rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (30-article API index JSON)") { legacy_serialize.call }
      x.report("Rust Magnus (30-article API index JSON)") { native_serialize.call }
      x.compare!
    end

    # --- show (single article with 25 KB HTML + 15 KB Markdown) ---
    show_row = rows.first
    show_flat = articles_flat.first(28)
    show_body_html = "<p>Hello &amp; <b>Rust</b> streaming JSON serialization.</p>\n" * 420
    show_body_md = "## Section\n\nRust > Ruby for JSON serialization.\n\n" * 300
    legacy_show = lambda do
      r = show_row
      u = users[r[:user_idx]]
      article_url = Addressable::URI.parse(base_urls[r[:base_url_idx]]).join(r[:url_path]).normalize.to_s
      cover_url = cf_template.expand(
        domain: "media2.dev.to", directory: "cdn-cgi",
        options: { width: 1000, height: 420, fit: "cover", gravity: "auto", format: "auto" },
        src: r[:main_image]
      ).to_s
      social_url = cf_template.expand(
        domain: "media2.dev.to", directory: "cdn-cgi",
        options: { width: 1200, height: 627, fit: "cover", gravity: "auto", format: "auto" },
        src: r[:main_image]
      ).to_s
      tag_list = r[:cached_tag_list].split(", ")
      entry = {
        "type_of" => "article", "id" => r[:id], "title" => r[:title], "description" => r[:description],
        "readable_publish_date" => r[:published_at].strftime("%b %-e"), "slug" => r[:slug],
        "path" => r[:path], "url" => article_url, "comments_count" => r[:comments_count],
        "public_reactions_count" => r[:public_reactions_count], "collection_id" => r[:collection_id],
        "published_timestamp" => r[:published_at].iso8601, "language" => r[:language],
        "subforem_id" => r[:subforem_id], "ai_disclosure_level" => ai_keys[r[:ai_disclosure_idx]],
        "ai_disclosure_label" => ai_labels[r[:ai_disclosure_idx]],
        "positive_reactions_count" => r[:public_reactions_count], "cover_image" => cover_url,
        "social_image" => social_url, "canonical_url" => article_url,
        "created_at" => r[:created_at].iso8601, "edited_at" => nil, "crossposted_at" => nil,
        "published_at" => r[:published_at].iso8601, "last_comment_at" => r[:last_comment_at].iso8601,
        "reading_time_minutes" => r[:reading_time], "tag_list" => r[:cached_tag_list], "tags" => tag_list,
        "body_html" => show_body_html, "body_markdown" => show_body_md,
        "user" => {
          "name" => u[:name], "username" => u[:username], "twitter_username" => u[:twitter_username],
          "github_username" => u[:github_username], "user_id" => u[:id], "website_url" => u[:website_url],
          "profile_image" => u[:profile_image], "profile_image_90" => u[:profile_image_90]
        }
      }
      if r[:org_idx] >= 0
        o = orgs[r[:org_idx]]
        entry["organization"] = {
          "name" => o[:name], "username" => o[:username], "slug" => o[:slug],
          "profile_image" => o[:profile_image], "profile_image_90" => o[:profile_image_90]
        }
      end
      ft = tag_list.lazy.filter_map { |t| flare_tags.detect { |f| f[:match_name] == t } }.first
      if ft
        entry["flare_tag"] = {
          "name" => ft[:name], "bg_color_hex" => ft[:bg_color_hex], "text_color_hex" => ft[:text_color_hex]
        }
      end
      ActiveSupport::JSON.encode(entry, escape_html_entities: true)
    end
    native_show = lambda do
      ForemNative.serialize_api_article_show_json(
        show_flat, show_body_html, show_body_md, users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
      )
    end
    raise "API article show benchmark parity failure!" unless native_show.call == legacy_show.call

    puts "\n=== API Article Show Streaming JSON Benchmark (25 KB HTML + 15 KB MD) ==="
    ruby_show_mem = MemoryProfiler.report { legacy_show.call }
    rust_show_mem = MemoryProfiler.report { native_show.call }
    puts "Ruby Legacy Ruby-heap allocations (1 run): #{ruby_show_mem.total_allocated} objects " \
         "(#{ruby_show_mem.total_allocated_memsize} bytes)"
    puts "Rust Magnus Ruby-heap allocations (1 run): #{rust_show_mem.total_allocated} objects " \
         "(#{rust_show_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (API show JSON)") { legacy_show.call }
      x.report("Rust Magnus (API show JSON)") { native_show.call }
      x.compare!
    end

    # --- search (single-hit with body_markdown & multi-hit without body_markdown) ---
    search_single_md = "## Search Result\n\nRust > Ruby for JSON serialization.\n\n" * 60
    legacy_search_single = lambda do
      r = show_row
      u = users[r[:user_idx]]
      article_url = Addressable::URI.parse(base_urls[r[:base_url_idx]]).join(r[:url_path]).normalize.to_s
      cover_url = cf_template.expand(
        domain: "media2.dev.to", directory: "cdn-cgi",
        options: { width: 1000, height: 420, fit: "cover", gravity: "auto", format: "auto" },
        src: r[:main_image]
      ).to_s
      social_url = cf_template.expand(
        domain: "media2.dev.to", directory: "cdn-cgi",
        options: { width: 1200, height: 627, fit: "cover", gravity: "auto", format: "auto" },
        src: r[:main_image]
      ).to_s
      tag_list = r[:cached_tag_list].split(", ")
      entry = {
        "type_of" => "article", "id" => r[:id], "title" => r[:title], "description" => r[:description],
        "readable_publish_date" => r[:published_at].strftime("%b %-e"), "slug" => r[:slug],
        "path" => r[:path], "url" => article_url, "comments_count" => r[:comments_count],
        "public_reactions_count" => r[:public_reactions_count], "collection_id" => r[:collection_id],
        "published_timestamp" => r[:published_at].iso8601, "language" => r[:language],
        "subforem_id" => r[:subforem_id], "ai_disclosure_level" => ai_keys[r[:ai_disclosure_idx]],
        "ai_disclosure_label" => ai_labels[r[:ai_disclosure_idx]],
        "positive_reactions_count" => r[:public_reactions_count], "cover_image" => cover_url,
        "social_image" => social_url, "canonical_url" => article_url,
        "created_at" => r[:created_at].iso8601, "edited_at" => nil, "crossposted_at" => nil,
        "published_at" => r[:published_at].iso8601, "last_comment_at" => r[:last_comment_at].iso8601,
        "reading_time_minutes" => r[:reading_time], "body_markdown" => search_single_md,
        "tag_list" => tag_list, "tags" => r[:cached_tag_list],
        "user" => {
          "name" => u[:name], "username" => u[:username], "twitter_username" => u[:twitter_username],
          "github_username" => u[:github_username], "user_id" => u[:id], "website_url" => u[:website_url],
          "profile_image" => u[:profile_image], "profile_image_90" => u[:profile_image_90]
        }
      }
      if r[:org_idx] >= 0
        o = orgs[r[:org_idx]]
        entry["organization"] = {
          "name" => o[:name], "username" => o[:username], "slug" => o[:slug],
          "profile_image" => o[:profile_image], "profile_image_90" => o[:profile_image_90]
        }
      end
      ft = tag_list.lazy.filter_map { |t| flare_tags.detect { |f| f[:match_name] == t } }.first
      if ft
        entry["flare_tag"] = {
          "name" => ft[:name], "bg_color_hex" => ft[:bg_color_hex], "text_color_hex" => ft[:text_color_hex]
        }
      end
      ActiveSupport::JSON.encode([entry], escape_html_entities: true)
    end
    native_search_single = lambda do
      ForemNative.serialize_api_articles_search_json(
        show_flat, true, search_single_md, users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
      )
    end
    unless native_search_single.call == legacy_search_single.call
      raise "API articles search (single-hit) parity failure!"
    end

    native_search_multi = lambda do
      ForemNative.serialize_api_articles_search_json(
        articles_flat, false, nil, users_flat, orgs_flat, flare_tags_flat, base_urls, cfg
      )
    end
    raise "API articles search (multi-hit) parity failure!" unless native_search_multi.call == legacy_serialize.call

    puts "\n=== API Articles Search Streaming JSON Benchmark (single-hit with MD & 30-article multi-hit) ==="
    ruby_s1_mem = MemoryProfiler.report { legacy_search_single.call }
    rust_s1_mem = MemoryProfiler.report { native_search_single.call }
    puts "Single-hit Ruby-heap allocations: Ruby #{ruby_s1_mem.total_allocated} objects " \
         "(#{ruby_s1_mem.total_allocated_memsize} bytes) vs Rust #{rust_s1_mem.total_allocated} objects " \
         "(#{rust_s1_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (search single-hit + MD)") { legacy_search_single.call }
      x.report("Rust Magnus (search single-hit + MD)") { native_search_single.call }
      x.compare!
    end
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (search 30-article multi-hit)") { legacy_serialize.call }
      x.report("Rust Magnus (search 30-article multi-hit)") { native_search_multi.call }
      x.compare!
    end

    # --- me (30 articles x 3 KB Markdown) ---
    me_user = users.first
    me_user_flat = [
      me_user[:id], me_user[:name], me_user[:username], me_user[:twitter_username],
      me_user[:github_username], me_user[:website_url], me_user[:profile_image], me_user[:profile_image_90]
    ]
    me_md = "## My Article\n\nSome markdown content with <tags> & details.\n\n" * 50
    me_rows = rows.map { |r| r.merge(page_views_count: r[:id] % 5_000, body_markdown: me_md) }
    me_articles_flat = me_rows.flat_map do |r|
      [
        r[:id], r[:org_idx], r[:base_url_idx], r[:url_path], r[:title], r[:description], r[:published],
        r[:published_at].tv_sec, r[:published_at].tv_usec / 1000, r[:crossposted_at]&.tv_sec,
        r[:slug], r[:path], r[:comments_count], r[:public_reactions_count], r[:page_views_count],
        r[:body_markdown], r[:main_image], r[:cached_tag_list], r[:canonical_url], r[:reading_time]
      ]
    end
    legacy_me = lambda do
      entries = me_rows.map do |r|
        article_url = Addressable::URI.parse(base_urls[r[:base_url_idx]]).join(r[:url_path]).normalize.to_s
        cover_url = cf_template.expand(
          domain: "media2.dev.to", directory: "cdn-cgi",
          options: { width: 1000, height: 420, fit: "cover", gravity: "auto", format: "auto" },
          src: r[:main_image]
        ).to_s
        tag_list = r[:cached_tag_list].split(", ")
        entry = {
          "type_of" => "article", "id" => r[:id], "title" => r[:title], "description" => r[:description],
          "published" => r[:published], "published_at" => r[:published_at].strftime("%Y-%m-%dT%H:%M:%S.%3NZ"),
          "slug" => r[:slug], "path" => r[:path], "url" => article_url,
          "comments_count" => r[:comments_count], "public_reactions_count" => r[:public_reactions_count],
          "page_views_count" => r[:page_views_count], "published_timestamp" => r[:published_at].iso8601,
          "body_markdown" => r[:body_markdown], "positive_reactions_count" => r[:public_reactions_count],
          "cover_image" => cover_url, "tag_list" => tag_list, "canonical_url" => article_url,
          "reading_time_minutes" => r[:reading_time],
          "user" => {
            "name" => me_user[:name], "username" => me_user[:username],
            "twitter_username" => me_user[:twitter_username], "github_username" => me_user[:github_username],
            "user_id" => me_user[:id], "website_url" => me_user[:website_url],
            "profile_image" => me_user[:profile_image], "profile_image_90" => me_user[:profile_image_90]
          }
        }
        if r[:org_idx] >= 0
          o = orgs[r[:org_idx]]
          entry["organization"] = {
            "name" => o[:name], "username" => o[:username], "slug" => o[:slug],
            "profile_image" => o[:profile_image], "profile_image_90" => o[:profile_image_90]
          }
        end
        ft = tag_list.lazy.filter_map { |t| flare_tags.detect { |f| f[:match_name] == t } }.first
        if ft
          entry["flare_tag"] = {
            "name" => ft[:name], "bg_color_hex" => ft[:bg_color_hex], "text_color_hex" => ft[:text_color_hex]
          }
        end
        entry
      end
      ActiveSupport::JSON.encode(entries, escape_html_entities: true)
    end
    native_me = lambda do
      ForemNative.serialize_api_articles_me_json(
        me_articles_flat, me_user_flat, orgs_flat, flare_tags_flat, base_urls, cfg
      )
    end
    raise "API articles /me benchmark parity failure!" unless native_me.call == legacy_me.call

    puts "\n=== API Articles /me Streaming JSON Benchmark (30 articles x 3 KB MD) ==="
    ruby_me_mem = MemoryProfiler.report { legacy_me.call }
    rust_me_mem = MemoryProfiler.report { native_me.call }
    puts "Ruby Legacy Ruby-heap allocations (1 run): #{ruby_me_mem.total_allocated} objects " \
         "(#{ruby_me_mem.total_allocated_memsize} bytes)"
    puts "Rust Magnus Ruby-heap allocations (1 run): #{rust_me_mem.total_allocated} objects " \
         "(#{rust_me_mem.total_allocated_memsize} bytes)"
    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (30-article API /me JSON)") { legacy_me.call }
      x.report("Rust Magnus (30-article API /me JSON)") { native_me.call }
      x.compare!
    end
  end

  desc "Benchmark Homepage::ArticleSerializer streaming JSON serialization (Rust vs Legacy Ruby)"
  task benchmark_homepage_articles: :environment do
    require "addressable/template"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    reaction_categories = [
      { slug: "like", name: "Like", icon: "sparkle-heart", position: 1 },
      { slug: "unicorn", name: "Unicorn", icon: "multi-unicorn", position: 2 },
      { slug: "exploding_head", name: "Exploding Head", icon: "exploding-head", position: 3 },
      { slug: "raised_hands", name: "Raised Hands", icon: "raised-hands", position: 4 },
      { slug: "fire", name: "Fire", icon: "fire", position: 5 },
    ]
    cats_flat = reaction_categories.flat_map { |c| [c[:slug], c[:name], c[:icon], c[:position]] }
    cat_by_slug = reaction_categories.index_by { |c| c[:slug] }

    users = Array.new(20) do |u|
      {
        name: "Author #{u}",
        profile_image_90: "https://media2.dev.to/90/#{u}.png",
        username: "author_#{u}",
        cached_base_subscriber: (u % 3).zero?,
        cached_community_leader: (u % 5).zero?
      }
    end
    users_flat = users.flat_map do |u|
      [u[:name], u[:profile_image_90], u[:username], u[:cached_base_subscriber], u[:cached_community_leader]]
    end

    orgs = Array.new(5) do |o|
      { name: "Org #{o}", profile_image_90: "https://media2.dev.to/org90/#{o}.png", slug: "org-#{o}" }
    end
    orgs_flat = orgs.flat_map { |o| [o[:name], o[:profile_image_90], o[:slug]] }

    flare_tags = [
      { match_name: "ama", name: "ama", bg_color_hex: "#f3f3f3", text_color_hex: "#cccccc" },
      { match_name: "discuss", name: "discuss", bg_color_hex: "#71EA8B", text_color_hex: "#FFFFFF" },
    ]
    flare_tags_flat = flare_tags.flat_map { |f| [f[:match_name], f[:name], f[:bg_color_hex], f[:text_color_hex]] }
    flare_by_name = flare_tags.index_by { |f| f[:match_name] }

    cfg = [2026, 1, "media2.dev.to", "cdn-cgi", true]
    rows = Array.new(60) do |i|
      pub = 1_772_409_600 + (i * 3600)
      {
        id: 80_000 + i, user_idx: i % 20, org_idx: (i % 4).zero? ? i % 5 : -1,
        favorited_by_user_id: (i % 6).zero? ? 42 : nil, path: "/author_#{i % 20}/feed-post-#{i}",
        public_reactions_count: i * 8, reading_time: 4, title: "Homepage Feed Article ##{i} <2026>",
        user_id: 100 + (i % 20), comments_count: i, displayed_comments_count: (i % 3).zero? ? i + 1 : 0,
        video_duration_in_seconds: (i % 5).zero? ? 125 + i : 0,
        video_thumbnail_url: (i % 5).zero? ? "https://img.example.com/v-#{i}.jpg" : nil,
        cached_tag_list: (i % 3).zero? ? "ruby, discuss, ama" : "ruby, rails, webdev",
        published_at_sec: pub, crossposted_at_sec: nil
      }
    end
    counts_by_row = Array.new(60) do |i|
      [["like", (i % 15) + 1], ["unicorn", i % 10], ["fire", i % 7], ["readinglist", 12]]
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

    cf_template = Addressable::Template.new("https://{domain}/{directory}/image/{options*}/{src}")
    legacy_serialize = lambda do
      result = rows.each_with_index.map do |r, idx|
        u = users[r[:user_idx]]
        o = r[:org_idx] >= 0 ? orgs[r[:org_idx]] : nil
        video_url = if r[:video_thumbnail_url]
                      cf_template.expand(
                        domain: "media2.dev.to", directory: "cdn-cgi",
                        options: { width: 880, height: nil, fit: "scale-down", gravity: "auto", format: "auto" },
                        src: r[:video_thumbnail_url]
                      ).to_s
                    end
        parts = ActiveSupport::Duration.build(r[:video_duration_in_seconds]).parts.reverse_merge(
          seconds: 0, minutes: 0, hours: 0,
        )
        mm_ss = format("%<minutes>02d:%<seconds>02d", parts)
        dur = parts[:hours] < 1 ? mm_ss : "#{parts[:hours]}:#{mm_ss}"
        tags = r[:cached_tag_list].split(", ")
        matched_flare = tags.detect { |t| flare_by_name.key?(t) }
        flare_obj = if matched_flare
                      ft = flare_by_name[matched_flare]
                      { "name" => ft[:name], "bg_color_hex" => ft[:bg_color_hex],
                        "text_color_hex" => ft[:text_color_hex] }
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
          "class_name" => "Article", "cloudinary_video_url" => video_url,
          "favorited_by_user_id" => r[:favorited_by_user_id], "id" => r[:id], "path" => r[:path],
          "public_reactions_count" => r[:public_reactions_count],
          "readable_publish_date" => Time.at(r[:published_at_sec]).utc.strftime("%b %-e"),
          "reading_time" => r[:reading_time], "title" => r[:title], "user_id" => r[:user_id],
          "public_reaction_categories" => top_cats,
          "comments_count" => r[:displayed_comments_count].zero? ? r[:comments_count] : r[:displayed_comments_count],
          "video_duration_string" => dur, "published_at_int" => r[:published_at_sec], "tag_list" => tags,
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
            "name" => o[:name], "profile_image_90" => o[:profile_image_90], "slug" => o[:slug]
          }
        end
        entry
      end
      ActiveSupport::JSON.encode({ "result" => result }, escape_html_entities: true)
    end

    native_serialize = lambda do
      ForemNative.serialize_homepage_articles_json(
        articles_flat, users_flat, orgs_flat, flare_tags_flat, cats_flat, counts_flat, counts_lens, cfg
      )
    end

    raise "Homepage articles benchmark parity failure!" unless native_serialize.call == legacy_serialize.call

    puts "\n=== Homepage Articles Streaming JSON Benchmark (60 articles, serializer-only on prepared fixtures) ==="
    puts "Note: Excludes controller queries, payload construction, cache lookups, and fallback."
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust heap allocations)."
    ruby_mem = MemoryProfiler.report { legacy_serialize.call }
    rust_mem = MemoryProfiler.report { native_serialize.call }
    puts "Ruby Legacy Ruby-heap allocations (1 run): #{ruby_mem.total_allocated} objects " \
         "(#{ruby_mem.total_allocated_memsize} bytes)"
    puts "Rust Magnus Ruby-heap allocations (1 run): #{rust_mem.total_allocated} objects " \
         "(#{rust_mem.total_allocated_memsize} bytes)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (60-article homepage feed JSON)") { legacy_serialize.call }
      x.report("Rust Magnus (60-article homepage feed JSON)") { native_serialize.call }
      x.compare!
    end
  end

  desc "Benchmark ReactionsController#index streaming JSON serialization (Rust vs Legacy Ruby)"
  task benchmark_reactions: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    reaction_columns = %w[id category reactable_id reactable_type user_id created_at updated_at points status]
    now = Time.utc(2026, 11, 24, 15, 50, 31, 123_456)
    article_reaction_rows = [
      [101, "readinglist", 42_000, "Article", 7_777, now, now, 1.0, "valid"],
      [102, "like", 42_000, "Article", 7_777, now, now, 1.0, "valid"],
      [103, "unicorn", 42_000, "Article", 7_777, now, now, 1.0, "valid"],
    ]
    article_counts = [
      { category: "like", count: 142 },
      { category: "unicorn", count: 19 },
      { category: "exploding_head", count: 8 },
      { category: "raised_hands", count: 11 },
      { category: "fire", count: 24 },
      { category: "readinglist", count: 65 },
    ]
    comment_rows = Array.new(120) { |i| [900_000 + i, i % 15] }
    comment_reaction_hashes = Array.new(8) do |i|
      {
        "id" => 500_000 + i, "category" => "like", "reactable_id" => 900_000 + (i * 10),
        "reactable_type" => "Comment", "user_id" => 7_777, "created_at" => now, "updated_at" => now,
        "points" => 1.0, "status" => "valid"
      }
    end

    legacy_article_reactions = lambda do
      cat_idx = reaction_columns.index("category")
      readinglist, public_rows = article_reaction_rows.partition { |r| r[cat_idx] == "readinglist" }
      reactions = (public_rows + readinglist).map { |r| reaction_columns.zip(r).to_h }
      ActiveSupport::JSON.encode(
        current_user: { id: 7_777 },
        reactions: reactions,
        article_reaction_counts: article_counts,
      )
    end
    native_article_reactions = lambda do
      ForemNative.serialize_article_reactions_json(7_777, reaction_columns, article_reaction_rows, article_counts)
    end

    legacy_comment_reactions = lambda do
      ActiveSupport::JSON.encode(
        current_user: { id: 7_777 },
        reactions: comment_reaction_hashes,
        public_reaction_counts: comment_rows.map { |cid, count| { id: cid, count: count } },
      )
    end
    native_comment_reactions = lambda do
      ForemNative.serialize_comment_reactions_json(7_777, reaction_columns, comment_reaction_hashes, comment_rows)
    end

    unless native_article_reactions.call == legacy_article_reactions.call
      raise "Article reactions benchmark parity failure!"
    end
    unless native_comment_reactions.call == legacy_comment_reactions.call
      raise "Comment reactions benchmark parity failure!"
    end

    puts "\n=== ReactionsController#index Streaming JSON Benchmark ==="
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust heap allocations)."
    art_ruby_mem = MemoryProfiler.report { legacy_article_reactions.call }
    art_rust_mem = MemoryProfiler.report { native_article_reactions.call }
    puts "Article Reactions (3 user reactions + 6 counts) — Ruby: #{art_ruby_mem.total_allocated} objs " \
         "(#{art_ruby_mem.total_allocated_memsize} B) vs Rust: #{art_rust_mem.total_allocated} objs " \
         "(#{art_rust_mem.total_allocated_memsize} B)"

    cmt_ruby_mem = MemoryProfiler.report { legacy_comment_reactions.call }
    cmt_rust_mem = MemoryProfiler.report { native_comment_reactions.call }
    puts "Comment Reactions (8 user reactions + 120 comments) — Ruby: #{cmt_ruby_mem.total_allocated} objs " \
         "(#{cmt_ruby_mem.total_allocated_memsize} B) vs Rust: #{cmt_rust_mem.total_allocated} objs " \
         "(#{cmt_rust_mem.total_allocated_memsize} B)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (article reactions JSON)") { legacy_article_reactions.call }
      x.report("Rust Magnus (article reactions JSON)") { native_article_reactions.call }
      x.compare!
    end

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (120-comment reactions JSON)") { legacy_comment_reactions.call }
      x.report("Rust Magnus (120-comment reactions JSON)") { native_comment_reactions.call }
      x.compare!
    end
  end

  desc "Benchmark Api::UsersController & Api::OrganizationsController streaming JSON serialization"
  task benchmark_api_users_orgs: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    joined_time = Time.utc(2026, 1, 5, 8, 30, 0)
    user_row = [
      42, "ada", "Ada <Lovelace> & Co.", "ada_dev", "adalovelace",
      "Systems engineer & writer 🚀", "London, UK", "https://ada.example.com",
      joined_time.tv_sec, "https://cdn.example.com/ada-320.png"
    ]
    badge_ids = [1, 7, 19, 42, 108]
    users_flat = Array.new(30) do |i|
      t = Time.utc(2024, (i % 12) + 1, (i % 28) + 1, 12, 0, 0)
      [
        1000 + i, "dev_#{i}", "Developer #{i} <Team>", "dev_tw_#{i}", "dev_gh_#{i}",
        "Building Forem & friends #{i}", "City #{i}", "https://dev#{i}.example.com",
        t.tv_sec, "https://cdn.example.com/u#{i}-320.png"
      ]
    end.flatten(1)
    org_row = [
      10, "forem", "Forem & Friends", "Open source <community> software",
      "forem", "forem", "https://forem.com", "Remote",
      "Ruby, Rails, Rust, Preact", "Where communities thrive",
      "Started in 2016 to power open-source communities.",
      Time.utc(2026, 11, 24, 19, 0, 0).tv_sec,
      "https://cdn.example.com/forem-640.png"
    ]

    legacy_user_me = lambda do
      ActiveSupport::JSON.encode(
        type_of: "user",
        id: user_row[0],
        username: user_row[1],
        name: user_row[2],
        twitter_username: user_row[3],
        github_username: user_row[4],
        email: "ada@example.com",
        summary: user_row[5],
        location: user_row[6],
        website_url: user_row[7],
        joined_at: I18n.l(Time.at(user_row[8]).utc, format: :json, locale: :en),
        profile_image: user_row[9],
        badge_ids: badge_ids,
        followers_count: 128,
      )
    end
    native_user_me = lambda do
      ForemNative.serialize_api_user_json(
        user_row,
        extended: true,
        email: "ada@example.com",
        badge_ids: badge_ids,
        followers_count: 128,
      )
    end

    legacy_org_users = lambda do
      arr = []
      users_flat.each_slice(10) do |row|
        arr << {
          type_of: "user",
          id: row[0],
          username: row[1],
          name: row[2],
          twitter_username: row[3],
          github_username: row[4],
          summary: row[5],
          location: row[6],
          website_url: row[7],
          joined_at: I18n.l(Time.at(row[8]).utc, format: :json, locale: :en),
          profile_image: row[9]
        }
      end
      ActiveSupport::JSON.encode(arr)
    end
    native_org_users = -> { ForemNative.serialize_api_users_json(users_flat) }

    legacy_org_show = lambda do
      ActiveSupport::JSON.encode(
        type_of: "organization",
        id: org_row[0],
        username: org_row[1],
        name: org_row[2],
        summary: org_row[3],
        twitter_username: org_row[4],
        github_username: org_row[5],
        url: org_row[6],
        location: org_row[7],
        tech_stack: org_row[8],
        tag_line: org_row[9],
        story: org_row[10],
        joined_at: Time.at(org_row[11]).utc.iso8601,
        profile_image: org_row[12],
      )
    end
    native_org_show = -> { ForemNative.serialize_api_organization_json(org_row) }

    raise "API user benchmark parity failure!" unless native_user_me.call == legacy_user_me.call
    raise "API org users benchmark parity failure!" unless native_org_users.call == legacy_org_users.call
    raise "API org show benchmark parity failure!" unless native_org_show.call == legacy_org_show.call

    puts "\n=== Api::UsersController & Api::OrganizationsController Streaming JSON Benchmark ==="
    puts "Note: Serializer-only benchmark on prepared fixtures (excludes DB queries and ActiveRecord hydration)."
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust heap allocations)."

    [
      ["V1 User /me", legacy_user_me, native_user_me],
      ["Organization Users (30)", legacy_org_users, native_org_users],
      ["Organization Show", legacy_org_show, native_org_show],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "#{label} — Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"

      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby Legacy (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark ArticlesController#feed streaming RSS 2.0 XML serialization (Rust vs Builder::XmlMarkup)"
  task benchmark_rss_feed: :environment do
    require "benchmark/ips"
    require "memory_profiler"
    require "builder"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    rss_channel = [
      "DEV Community: Alice",
      "The latest articles on DEV Community by Alice (@alice).",
      "https://dev.to/alice",
      true,
      "https://dev.to/uploads/user/profile_image/1/avatar.png",
      "DEV Community: Alice",
      "https://dev.to/alice",
      "https://dev.to/feed/alice?page=1&sort=latest",
      "en",
    ]
    sample_body = (
      "<p>Building high-throughput <strong>Rust &amp; Ruby</strong> pipelines with " \
      "<code>&lt;T: Copy&gt;</code> and zero-copy slices — 🚀 café.</p>\n" * 40
    )
    rss_items = Array.new(12) do |i|
      link = "https://dev.to/alice/post-#{i}"
      [
        "Deep Dive ##{i}: Rust & Ruby <3 Performance",
        "Alice Developer",
        1_795_553_448 - (i * 3600),
        0,
        link,
        link,
        sample_body,
        "rust, ruby, performance, webdev",
      ]
    end.flatten(1)

    legacy_rss = lambda do
      xml = Builder::XmlMarkup.new(indent: 2)
      xml.instruct! :xml, version: "1.0"
      xml.rss(:version => "2.0",
              "xmlns:atom" => "http://www.w3.org/2005/Atom",
              "xmlns:dc" => "http://purl.org/dc/elements/1.1/") do
        xml.channel do
          xml.title rss_channel[0]
          xml.description rss_channel[1]
          xml.link rss_channel[2]
          xml.image do
            xml.url rss_channel[4]
            xml.title rss_channel[5]
            xml.link rss_channel[6]
          end
          xml.tag! "atom:link", rel: "self", type: "application/rss+xml", href: rss_channel[7]
          xml.language rss_channel[8]
          rss_items.each_slice(8) do |title, creator, pub_sec, pub_off, link, guid, desc, tag_list|
            xml.item do
              xml.title title
              xml.tag!("dc:creator", creator)
              xml.pubDate Time.at(pub_sec, in: pub_off).to_fs(:rfc822) if pub_sec
              xml.link link
              xml.guid guid
              xml.description desc
              (tag_list || "").split(", ").each { |tag_name| xml.category tag_name }
            end
          end
        end
      end
      xml.target!
    end
    native_rss = -> { ForemNative.serialize_rss_feed_xml(rss_channel, rss_items) }

    raise "RSS feed benchmark parity failure!" unless native_rss.call == legacy_rss.call

    puts "\n=== ArticlesController#feed Streaming RSS 2.0 XML Benchmark (12 items) ==="
    puts "Note: Serializer-only benchmark on prepared fixtures (excludes DB queries and description sanitization)."
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust heap allocations)."
    rss_ruby_mem = MemoryProfiler.report { legacy_rss.call }
    rss_rust_mem = MemoryProfiler.report { native_rss.call }
    puts "RSS Feed (12 items) — Ruby: #{rss_ruby_mem.total_allocated} objs " \
         "(#{rss_ruby_mem.total_allocated_memsize} B) " \
         "vs Rust: #{rss_rust_mem.total_allocated} objs (#{rss_rust_mem.total_allocated_memsize} B)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (Builder::XmlMarkup 12 items)") { legacy_rss.call }
      x.report("Rust Magnus (serialize_rss_feed_xml 12 items)") { native_rss.call }
      x.compare!
    end
  end

  desc "Benchmark comment page sanitized_text_preview (Rust vs ActionView truncate+sanitize)"
  task benchmark_sanitized_text_preview: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    view = ActionView::Base.with_empty_template_cache.new(ActionView::LookupContext.new([]), {}, nil)
    paragraph = %(<p>Rust &amp; Ruby <a href="https://dev.to/a?b=1&amp;c=2">link</a> caf&eacute; "it's" 😀</p>\n)
    svg = %(<svg viewBox="0 0 24 24"><title>Enter fullscreen mode</title><path d="M0 0"></path></svg>\n)
    sample_html = "#{paragraph}<pre><code>a &lt; b</code></pre>\n#{svg}" * 30

    legacy = -> { view.truncate(view.sanitize(sample_html, tags: []), length: 150) }
    native = -> { ForemNative.sanitized_text_preview(sample_html, 150) }

    raise "sanitized_text_preview benchmark parity failure!" unless native.call == legacy.call

    puts "\n=== Comment Page sanitized_text_preview Benchmark (#{sample_html.bytesize} bytes, length: 150) ==="
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust/libxml2 C heap allocations)."
    ruby_mem = MemoryProfiler.report { legacy.call }
    rust_mem = MemoryProfiler.report { native.call }
    puts "Preview — Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
         "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby Legacy (truncate + sanitize)") { legacy.call }
      x.report("Rust Magnus (sanitized_text_preview)") { native.call }
      x.compare!
    end
  end

  desc "Benchmark collection API streaming JSON serializers (tags, follows, followers, podcasts, videos, readinglist)"
  task benchmark_api_collections: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    tags_flat = Array.new(100) do |i|
      [i + 1, "tag#{i}", "#112233", "#ffffff", "Short summary for tag <#{i}> & friends"]
    end.flatten(1)
    followers_flat = Array.new(80) do |i|
      [1000 + i, 1_795_546_800 - (i * 60), 5000 + i, "Follower <#{i}>", "/follower#{i}", "follower#{i}",
       "https://cdn.example.com/u#{i}-60.png"]
    end.flatten(1)
    videos_flat = Array.new(24) do |i|
      [200 + i, "/dev/video-#{i}", "https://media.example.com/v#{i}.jpg", "https://v.example.com/#{i}.m3u8",
       "Video <#{i}> & Demo", 42, (125 + (i * 60)).to_f, "https://v.example.com/#{i}.mp4", "Ada Lovelace"]
    end.flatten(1)
    videos_cfg = [0, nil, "cdn-cgi", true]

    legacy_tags = lambda do
      entries = tags_flat.each_slice(5).map do |id, name, bg, fg, summary|
        { id: id, name: name, bg_color_hex: bg, text_color_hex: fg, short_summary: summary }
      end
      ActiveSupport::JSON.encode(entries)
    end
    native_tags = -> { ForemNative.serialize_api_tags_json(tags_flat, escape_html: true) }

    legacy_followers = lambda do
      entries = followers_flat.each_slice(7).map do |id, sec, uid, name, path, uname, img|
        {
          type_of: "user_follower",
          id: id,
          created_at: Time.at(sec).utc.iso8601,
          user_id: uid,
          name: name,
          path: "/#{path.delete_prefix('/')}",
          username: uname || name,
          profile_image: img
        }
      end
      ActiveSupport::JSON.encode(entries)
    end
    native_followers = -> { ForemNative.serialize_api_followers_json(followers_flat, escape_html: true) }

    legacy_videos = lambda do
      entries = videos_flat.each_slice(9).map do |id, path, thumb, video, title, uid, dur, src, uname|
        parts = ActiveSupport::Duration.build(dur.to_i).parts.reverse_merge(seconds: 0, minutes: 0, hours: 0)
        mmss = format("%<minutes>02d:%<seconds>02d", parts)
        dur_str = parts[:hours] < 1 ? mmss : "#{parts[:hours]}:#{mmss}"
        {
          type_of: "video_article",
          id: id,
          path: path,
          cloudinary_video_url: thumb,
          video: video,
          title: title,
          user_id: uid,
          video_duration_in_minutes: dur_str,
          video_source_url: src,
          user: { name: uname }
        }
      end
      ActiveSupport::JSON.encode(entries)
    end
    native_videos = -> { ForemNative.serialize_api_videos_json(videos_flat, videos_cfg) }

    raise "Tags benchmark parity failure!" unless native_tags.call == legacy_tags.call
    raise "Followers benchmark parity failure!" unless native_followers.call == legacy_followers.call
    raise "Videos benchmark parity failure!" unless native_videos.call == legacy_videos.call

    puts "\n=== Collection API Streaming JSON Benchmark (serializer-only on prepared fixtures) ==="
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust heap allocations)."

    [
      ["Tags (100)", legacy_tags, native_tags],
      ["Followers (80)", legacy_followers, native_followers],
      ["Videos (24)", legacy_videos, native_videos],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "#{label} — Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"

      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby Legacy (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark fused Html::Parser finalize pipeline (prefix_all_images + alerts + figures)"
  task benchmark_html_finalize: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    labels = %w[Note Tip Important Warning Caution]
    prefix_cfg = ["880", "dev.to", "assets.dev.to", "media2.dev.to", "dynamic"]
    sample_html = <<~HTML * 5
      <p>Read more at <a href="https://example.com/docs">docs</a> @alice</p>
      <p><img src="https://example.com/photo.jpg" alt="pic"></p>
      <figcaption>Diagram caption</figcaption>
      <blockquote>
      <p>[!TIP]
      Use single-pass Rust pipelines.</p>
      </blockquote>
    HTML

    native = lambda do
      ForemNative.postprocess_rendered_html(
        sample_html,
        app_domain: "dev.to",
        fullscreen_action_html: "",
        existing_usernames: ["alice"],
        base_url: "https://dev.to",
        run_target_blank: true,
        normalize_document: true,
        prefix_images_config: prefix_cfg,
        alert_labels: labels,
      )
    end
    legacy = lambda do
      parser = Html::Parser.new(sample_html)
      parser.__send__(:legacy_prefix_all_images, width: 880, synchronous_detail_detection: false, quality: "auto")
      parser.__send__(:legacy_transform_markdown_alerts)
      parser.__send__(:legacy_wrap_all_figures_with_tags)
    end

    puts "\n=== Html::Parser Fused Finalize Pipeline Benchmark (#{sample_html.bytesize} bytes) ==="
    puts "Note: MemoryProfiler counts Ruby heap allocations only (not Rust/libxml2 C heap allocations)."
    ruby_mem = MemoryProfiler.report { legacy.call }
    rust_mem = MemoryProfiler.report { native.call }
    puts "Finalize — Ruby/Nokogiri: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
         "vs Rust Magnus: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby/Nokogiri (prefix + alerts + figures)") { legacy.call }
      x.report("Rust Magnus (postprocess_rendered_html_full)") { native.call }
      x.compare!
    end
  end

  desc "Benchmark Comment#title (ForemNative.comment_title vs legacy Loofah + Nokogiri)"
  task benchmark_comment_title: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    sample_html = <<~HTML
      <p>Thanks <a class="mentioned-user" href="https://dev.to/ben">@ben</a>! Rust &amp; Ruby &lt;3 &mdash;
      "quoted" it's caf&eacute; 😀 東京&nbsp;tower is awesome and super fast for comment rendering.</p>
      <div class="highlight js-code-highlight"><pre class="highlight ruby"><code>a &lt; b &amp;&amp; c</code></pre></div>
    HTML
    comment = Comment.new(processed_html: sample_html)

    legacy = -> { comment.__send__(:legacy_title, 80) }
    native = -> { ForemNative.comment_title(sample_html, 80) }
    raise "Parity mismatch!" unless native.call == legacy.call

    puts "\n=== Comment#title Benchmark (#{sample_html.bytesize} bytes) ==="
    ruby_mem = MemoryProfiler.report { legacy.call }
    rust_mem = MemoryProfiler.report { native.call }
    puts "Comment#title(80) — Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
         "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"

    Benchmark.ips do |x|
      x.config(time: 2, warmup: 1)
      x.report("Ruby/Loofah+Nokogiri (legacy_title)") { legacy.call }
      x.report("Rust Magnus (comment_title)") { native.call }
      x.compare!
    end
  end

  desc "Benchmark Billboard Shadow DOM wrapping, bb param injection, and internal path extraction"
  task benchmark_billboard_html: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    raw_html = <<~HTML
      <style>h1 { color: red; }</style>
      <div class="promo"><h1>Hello &amp; Welcome</h1><p>Check <a href="https://dev.to/alice/post-1">post</a></p></div>
      <script type="module">console.log("hi");</script>
    HTML
    bb_html = '<p>Intro <a href="https://example.com?foo=bar">One</a> <a href="/articles/123?bb=9&amp;x=2">Two</a>.</p>'
    hosts = ["dev.to", "sub.dev.to"]
    billboard = Billboard.new(id: 42)
    wrapper = Billboards::ShadowDomWrapper.new(raw_html, billboard_id: 42, template: "authorship_box")

    cases = [
      [
        "ShadowDomWrapper#call",
        -> { wrapper.__send__(:legacy_call) },
        -> { wrapper.call },
      ],
      [
        "Billboard#with_bb_param",
        -> { billboard.__send__(:legacy_with_bb_param, bb_html) },
        -> { ForemNative.billboard_append_bb_param(bb_html, "42") },
      ],
      [
        "Billboard#extract_internal_article_paths",
        -> { billboard.__send__(:legacy_extract_internal_article_paths, raw_html, hosts) },
        -> { ForemNative.billboard_extract_internal_article_paths(raw_html, hosts) },
      ],
    ]

    cases.each do |label, legacy_fn, native_fn|
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby/Nokogiri (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark MarkdownProcessor & Redcarpet::Render::HTMLRouge native kernels"
  task benchmark_redcarpet_pipeline: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    md = (["# Heading", "", "- item 1", "  - item 2", "    - item 3", "plain prose line"] * 20).join("\n")
    img_html = '<img src="https://example.com/badge.png" alt="badge" title="v1"/>'
    parser = MarkdownProcessor::Parser.new(md)
    renderer = Redcarpet::Render::HTMLRouge.new(hard_wrap: true, link_attributes: { rel: "nofollow" })

    cases = [
      [
        "normalize_overly_nested_lists",
        -> { parser.__send__(:legacy_normalize_overly_nested_lists, md) },
        -> { ForemNative.normalize_overly_nested_lists(md) },
      ],
      [
        "redcarpet_extract_img_attrs",
        -> { Nokogiri::HTML(img_html).at_css("img").then { |i| [i["src"], i["alt"] || nil, i["title"] || nil] } },
        -> { ForemNative.redcarpet_extract_img_attrs(img_html) },
      ],
      [
        "redcarpet_render_header",
        lambda do
          anchor = renderer.__send__(:legacy_slugify, "🚀 Launch Day: <em>v2.0</em>!")
          <<~HEREDOC
            <h2>
              <a name="#{anchor}" href="##{anchor}" class="anchor">
              </a>
              🚀 Launch Day: <em>v2.0</em>!
            </h2>
          HEREDOC
        end,
        -> { ForemNative.redcarpet_render_header("🚀 Launch Day: <em>v2.0</em>!", 2) },
      ],
      [
        "redcarpet_render_link",
        -> { renderer.__send__(:legacy_link, "https://github.com/forem/forem", "Forem") },
        lambda do
          ForemNative.redcarpet_render_link(
            "https://github.com/forem/forem", "Forem", ' rel="nofollow"', "https://", "dev.to"
          )
        end,
      ],
    ]

    cases.each do |label, legacy_fn, native_fn|
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark SitemapsController XML serialization (ForemNative vs legacy Ruby ERB/Addressable)"
  task benchmark_sitemap_xml: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    base_url = "https://dev.to"
    base_uri = Addressable::URI.parse(base_url)
    now = Time.utc(2026, 11, 25, 12, 0, 0)
    rows = Array.new(750) { |i| ["/author_#{i}/article-slug-#{i}", now - i.hours] }

    legacy_urlset = lambda do
      out = +"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" \
             "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n"
      rows.each do |path, ts|
        loc = ERB::Util.html_escape(base_uri.join(path).normalize.to_s)
        lastmod = ERB::Util.html_escape(ts.strftime("%F"))
        out << "    <url>\n        <loc>#{loc}</loc>\n        <lastmod>#{lastmod}</lastmod>\n    </url>\n"
      end
      out << "</urlset>\n"
      out
    end
    native_urlset = -> { ForemNative.serialize_sitemap_urlset_xml(base_url, rows) }

    legacy_index = lambda do
      out = +"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" \
             "<sitemapindex xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n"
      (0..250).each do |n|
        loc = ERB::Util.html_escape(base_uri.join("sitemap-posts-#{n}.xml").normalize.to_s)
        out << "      <sitemap>\n          <loc>#{loc}</loc>\n      </sitemap>\n"
      end
      %w[sitemap-users.xml sitemap-tags.xml].each do |name|
        loc = ERB::Util.html_escape(base_uri.join(name).normalize.to_s)
        out << "  <sitemap>\n      <loc>#{loc}</loc>\n  </sitemap>\n"
      end
      out << "</sitemapindex>\n"
      out
    end
    native_index = -> { ForemNative.serialize_sitemap_index_xml(base_url, 187_500, 750) }

    [
      ["sitemap_urlset_xml (750 rows)", legacy_urlset, native_urlset],
      ["sitemap_index_xml (251 pages)", legacy_index, native_index],
    ].each do |label, legacy_fn, native_fn|
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark AnalyticsService activity aggregation & streaming JSON (ForemNative vs legacy Ruby)"
  task benchmark_analytics_activity: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    rng = Random.new(24_932)
    start_d = Date.new(2025, 11, 25)
    end_d = Date.new(2026, 11, 25)
    start_iso = start_d.iso8601
    end_iso = end_d.iso8601
    cutoff_d = end_d - AnalyticsService::DAILY_HISTORY_DAYS
    weekly_start_d = start_d.beginning_of_week
    weekly_start_iso = weekly_start_d.iso8601
    cutoff_iso = cutoff_d.iso8601
    domains_pool = %w[google.com dev.to github.com t.co reddit.com news.ycombinator.com sub.example.org]
    reaction_categories = ArticleActivity::REACTION_CATEGORIES

    activities = Array.new(50) do
      pv = {}
      rx = {}
      cm = {}
      rf = {}
      60.times do
        day = (start_d + rng.rand(0..365)).iso8601
        pv[day] = {
          "total" => rng.rand(5..400),
          "sum_read_seconds" => rng.rand(30..5_000),
          "logged_in_count" => rng.rand(1..30)
        }
        counts = reaction_categories.index_with { rng.rand(0..8) }
        counts["total"] = counts.values.sum
        counts["reactor_ids"] = Array.new(rng.rand(1..6)) { rng.rand(1..500) }
        rx[day] = counts
        cm[day] = rng.rand(0..10)
        rf[day] = { domains_pool[rng.rand(domains_pool.size)] => rng.rand(1..50) }
      end
      { daily_page_views: pv, daily_reactions: rx, daily_comments: cm, daily_referrers: rf }
    end

    pv_jsons = activities.map { |a| JSON.generate(a[:daily_page_views]) }
    rx_jsons = activities.map { |a| JSON.generate(a[:daily_reactions]) }
    cm_jsons = activities.map { |a| JSON.generate(a[:daily_comments]) }
    ref_jsons = activities.map { |a| JSON.generate(a[:daily_referrers]) }
    follows_by_iso = { weekly_start_iso => 4, end_iso => 2 }
    follows_total = 42
    window = [start_iso, end_iso, true, weekly_start_iso, cutoff_iso]
    engagement_hash = { total_followers: 42, engaged_followers: 10, ratio: 23.8 }
    engagement_json = engagement_hash.to_json

    legacy_grouped = lambda do
      parsed = pv_jsons.each_index.map do |i|
        {
          daily_page_views: JSON.parse(pv_jsons[i]),
          daily_reactions: JSON.parse(rx_jsons[i]),
          daily_comments: JSON.parse(cm_jsons[i])
        }
      end
      pv_raw = Hash.new { |h, k| h[k] = { "total" => 0, "sum_read_seconds" => 0, "logged_in_count" => 0 } }
      rx_raw = Hash.new do |h, k|
        h[k] = { "total" => 0, "like" => 0, "readinglist" => 0, "unicorn" => 0,
                 "exploding_head" => 0, "raised_hands" => 0, "fire" => 0, "reactor_ids" => [] }
      end
      cm_raw = Hash.new(0)
      parsed.each do |a|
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
          cm_raw[iso] += n.to_i if iso >= start_iso && iso <= end_iso
        end
      end
      bucket_dates = []
      week = weekly_start_d
      while week < cutoff_d
        bucket_dates << week
        week += 7
      end
      bucket_dates.concat(([cutoff_d, start_d].max..end_d).to_a)
      stats = {}
      bucket_dates.each do |date|
        iso = date.iso8601
        keys = if date < cutoff_d
                 ([date, start_d].max..[date + 6, cutoff_d - 1, end_d].min).map(&:iso8601)
               else
                 [iso]
               end
        rset = Set.new
        rx_b = { total: 0, like: 0, readinglist: 0, unicorn: 0,
                 exploding_head: 0, raised_hands: 0, fire: 0, unique_reactors: 0 }
        pv_t = 0
        pv_s = 0
        pv_l = 0
        keys.each do |d|
          if (sub = rx_raw[d]).present?
            rx_b[:total] += sub["total"].to_i
            reaction_categories.each { |c| rx_b[c.to_sym] += sub[c].to_i }
            sub["reactor_ids"].each { |uid| rset << uid }
          end
          sub = pv_raw[d]
          next if sub.blank?

          pv_t += sub["total"].to_i
          pv_s += sub["sum_read_seconds"].to_i
          pv_l += sub["logged_in_count"].to_i
        end
        rx_b[:unique_reactors] = rset.size
        pv_avg = pv_l.positive? ? (pv_s.to_f / pv_l).round : 0
        stats[iso] = {
          comments: { total: keys.sum { |d| cm_raw[d].to_i } },
          follows: { total: follows_by_iso[iso] || 0 },
          reactions: rx_b,
          page_views: { total: pv_t, average_read_time_in_seconds: pv_avg,
                        total_read_time_in_seconds: pv_t * pv_avg }
        }
      end
      stats
    end

    legacy_grouped_json = -> { legacy_grouped.call.to_json }
    native_grouped_json = lambda do
      ForemNative.analytics_grouped_by_day_json(
        pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
        start_iso: start_iso, end_iso: end_iso,
        weekly_bucketing: true, weekly_start_iso: weekly_start_iso, cutoff_iso: cutoff_iso
      )
    end

    legacy_dashboard_json = lambda do
      historical = legacy_grouped.call
      ref_counts = Hash.new(0)
      ref_jsons.each do |raw|
        JSON.parse(raw).each do |iso, day_hash|
          next unless iso >= start_iso && iso <= end_iso

          day_hash.each { |domain, n| ref_counts[domain] += n.to_i }
        end
      end
      pv_t = 0
      pv_s = 0
      pv_l = 0
      pv_jsons.each do |raw|
        JSON.parse(raw).each_value do |day|
          pv_t += day["total"].to_i
          pv_s += day["sum_read_seconds"].to_i
          pv_l += day["logged_in_count"].to_i
        end
      end
      pv_avg = pv_l.positive? ? (pv_s.to_f / pv_l).round : 0
      rx_t = { total: 0, like: 0, readinglist: 0, unicorn: 0,
               exploding_head: 0, raised_hands: 0, fire: 0, unique_reactors: 0 }
      rset = Set.new
      rx_jsons.each do |raw|
        JSON.parse(raw).each_value do |day|
          rx_t[:total] += day["total"].to_i
          reaction_categories.each { |c| rx_t[c.to_sym] += day[c].to_i }
          Array(day["reactor_ids"]).each { |uid| rset << uid }
        end
      end
      rx_t[:unique_reactors] = rset.size
      cm_t = cm_jsons.sum { |raw| JSON.parse(raw).values.sum(&:to_i) }
      domains = ref_counts.each_with_index
        .sort_by { |(_, n), idx| [-n, idx] }
        .first(20)
        .map { |(d, n), _| { domain: d, count: n } }
      {
        historical: historical,
        totals: {
          comments: { total: cm_t },
          follows: { total: follows_total },
          reactions: rx_t,
          page_views: { total: pv_t, average_read_time_in_seconds: pv_avg,
                        total_read_time_in_seconds: pv_t * pv_avg }
        },
        referrers: { domains: domains },
        top_contributors: [],
        follower_engagement: engagement_hash,
        start_date_floor: start_iso
      }.to_json
    end

    native_dashboard_json = lambda do
      ForemNative.analytics_dashboard_json(
        [pv_jsons, rx_jsons, cm_jsons, ref_jsons],
        follows_by_iso: follows_by_iso,
        follows_total: follows_total,
        window: window,
        top_referrers: 20,
        top_contributors_json: "[]",
        follower_engagement_json: engagement_json,
        start_date_floor_iso: start_iso,
      )
    end

    [
      ["analytics_grouped_by_day_json (50 articles, 366d)", legacy_grouped_json, native_grouped_json],
      ["analytics_dashboard_json (50 articles, 366d)", legacy_dashboard_json, native_dashboard_json],
    ].each do |label, legacy_fn, native_fn|
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Stories::FeedsController streaming JSON & cached fragment splicing"
  task benchmark_stories_feed: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    cats_flat = [
      "like", "Like", "heart", 1,
      "unicorn", "Unicorn", "unicorn", 2,
      "fire", "Fire", "fire", 3
    ]
    ai_labels = ["Assisted by AI", "Autonomous AI", "Human-written", "Not disclosed"]
    config = [2026, 0, nil, "cdn-cgi", true, *ai_labels, false]
    pub_sec = 1_795_000_000

    uncached_entries = []
    items_flat = []
    comments_flat = []
    comment_lens = []
    r_counts_flat = []
    r_counts_lens = []
    ruby_hashes = []

    35.times do |i|
      url = "https://dev.to/alice/post-#{i}"
      uncached_entries.push(nil, url, true, 12)
      items_flat.push(
        "Hello Rust & Ruby #{i}", "/alice/post-#{i}", 1000 + i, 7, 2, 15, nil, 5, nil, nil,
        pub_sec, 123, 5.0, 4.25, 420, "full_post", 1, nil, "no_ai",
        "Alice <Dev>", "alice", "alice", "https://img.example/a90.png", "https://img.example/a.png", true, false,
        false, nil, nil, nil, nil, nil, nil, nil,
        i.zero?, "https://img.example/cover.png", "rust, ruby, discuss", nil, nil, nil,
        true, "discuss", "#000000", "#ffffff",
        "Article", true, pub_sec, pub_sec, "#dddddd", nil, 125, "https://img.example/logo.png", nil
      )
      2.times do |c|
        comments_flat.push(
          2000 + (i * 2) + c, 8 + c, pub_sec, "<p>Comment #{c}</p>",
          "/bob/comment/#{i}_#{c}", "bob#{c}", "Bob #{c}", "https://img.example/b#{c}.png"
        )
      end
      comment_lens << 2
      r_counts_flat.push("like", 10, "unicorn", 3, "fire", 2)
      r_counts_lens << 3

      ruby_hashes << {
        "title" => "Hello Rust & Ruby #{i}", "path" => "/alice/post-#{i}", "id" => 1000 + i,
        "user_id" => 7, "comments_count" => 2, "public_reactions_count" => 15, "organization_id" => nil,
        "reading_time" => 5, "video_thumbnail_url" => nil, "video" => nil,
        "edited_at" => Time.at(pub_sec, 123_000).utc.iso8601(3),
        "experience_level_rating" => 5.0, "experience_level_rating_distribution" => 4.25,
        "main_image_height" => 420, "type_of" => "full_post", "subforem_id" => 1,
        "favorited_by_user_id" => nil, "ai_disclosure_level" => "no_ai",
        "user" => {
          "name" => "Alice <Dev>", "username" => "alice", "slug" => "alice",
          "profile_image_90" => "https://img.example/a90.png", "profile_image_url" => "https://img.example/a.png",
          "cached_base_subscriber?" => true, "cached_community_leader?" => false,
          "cached_base_subscriber" => true, "cached_community_leader" => false
        },
        "pinned" => i.zero?, "main_image" => "https://img.example/cover.png",
        "tag_list" => %w[rust ruby discuss],
        "flare_tag" => { "name" => "discuss", "bg_color_hex" => "#000000", "text_color_hex" => "#ffffff" },
        "class_name" => "Article", "cloudinary_video_url" => nil, "published_at_int" => pub_sec,
        "published_timestamp" => Time.at(pub_sec).utc.iso8601, "main_image_background_hex_color" => "#dddddd",
        "public_reaction_categories" => [
          { "slug" => "like", "name" => "Like", "icon" => "heart", "position" => 1 },
          { "slug" => "unicorn", "name" => "Unicorn", "icon" => "unicorn", "position" => 2 },
          { "slug" => "fire", "name" => "Fire", "icon" => "fire", "position" => 3 },
        ],
        "readable_publish_date" => Time.at(pub_sec).utc.strftime("%b %-d"),
        "video_duration_in_minutes" => "02:05", "ai_disclosure_label" => "Human-written",
        "top_comments" => Array.new(2) do |c|
          {
            "comment_id" => 2000 + (i * 2) + c, "user_id" => 8 + c,
            "published_timestamp" => Time.at(pub_sec).utc.iso8601, "published_at_int" => pub_sec,
            "safe_processed_html" => "<p>Comment #{c}</p>", "path" => "/bob/comment/#{i}_#{c}",
            "username" => "bob#{c}", "name" => "Bob #{c}", "profile_image_90" => "https://img.example/b#{c}.png"
          }
        end,
        "subforem_logo" => "https://img.example/logo.png", "context_note" => nil
      }
    end

    cached_frags = ruby_hashes.map { |h| ActiveSupport::JSON.encode(h) }
    cached_entries = []
    cached_frags.each_with_index do |frag, i|
      cached_entries.push(frag, "https://dev.to/alice/post-#{i}", true, 12)
    end
    marshaled_hashes = ruby_hashes.map { |h| Marshal.dump(h) }

    legacy_cached = lambda do
      arr = marshaled_hashes.each_with_index.map do |blob, i|
        Marshal.load(blob).merge( # rubocop:disable Security/MarshalLoad
          "url" => "https://dev.to/alice/post-#{i}", "current_user_signed_in" => true, "feed_config" => 12,
        )
      end
      ActiveSupport::JSON.encode(arr)
    end
    native_cached = lambda do
      ForemNative.serialize_stories_feed_json(cached_entries, [], [], [], [], [], [], config)[0]
    end

    legacy_uncached = lambda do
      arr = ruby_hashes.each_with_index.map do |h, i|
        h.merge("url" => "https://dev.to/alice/post-#{i}", "current_user_signed_in" => true, "feed_config" => 12)
      end
      ActiveSupport::JSON.encode(arr)
    end
    native_uncached = lambda do
      ForemNative.serialize_stories_feed_json(
        uncached_entries, items_flat, comments_flat, comment_lens,
        r_counts_flat, r_counts_lens, cats_flat, config
      )[0]
    end

    [
      ["stories_feed cached splice (35 stories)", legacy_cached, native_cached],
      ["stories_feed uncached stream (35 stories)", legacy_uncached, native_uncached],
    ].each do |label, legacy_fn, native_fn|
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark ProcessedHtmlFinalizable Cloudflare domain rewrite (ForemNative.gsub_literal vs String#gsub)"
  task benchmark_processed_html_final: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    prior = "media2.dev.to"
    current = "media.dev.to"
    paragraph = "<p>Writing fast Ruby extensions in Rust keeps tail latency predictable across articles.</p>\n"
    article_no_match = paragraph * 180
    article_with_matches = (
      (paragraph * 20) +
      "<p><img src=\"https://#{prior}/dynamic/image/width=800/a.png\" loading=\"lazy\"></p>\n"
    ) * 8
    comment_with_match = "<p>Nice post! <img src=\"https://#{prior}/c.png\"></p>" + (paragraph * 10)

    [
      ["17 KB article (no match)", article_no_match],
      ["17 KB article (8 matches)", article_with_matches],
      ["1 KB comment (1 match)", comment_with_match],
    ].each do |label, html|
      legacy_fn = -> { html.gsub(prior, current) }
      native_fn = -> { ForemNative.gsub_literal(html, prior, current) }
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 100.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 100.times { native_fn.call } }
      puts "\n=== #{label} (100 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby String#gsub (#{label})") { legacy_fn.call }
        x.report("Rust ForemNative.gsub_literal (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark SearchController & Search::* streaming JSON serializers"
  task benchmark_search_results: :environment do
    require "active_support/json"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    current_year = 2026
    base_sec = 1_772_323_200
    users = Array.new(12) do |i|
      { name: "Author <#{i}> & Co", profile_image_90: "https://media2.dev.to/90/#{i}.png", username: "author_#{i}" }
    end
    users_flat = users.flat_map { |u| [u[:name], u[:profile_image_90], u[:username]] }

    rl_rows = Array.new(60) do |i|
      {
        id: 1000 + i, user_id: 42, path: "/author_#{i % 12}/post-#{i}",
        published_at_sec: base_sec + (i * 3600), crossposted_at_sec: nil,
        reading_time: 3 + (i % 7), cached_tag_list: "rust, ruby, performance",
        title: "Search Reading List Item ##{i} <2026>", user_idx: i % 12
      }
    end
    rl_flat = rl_rows.flat_map do |r|
      [r[:id], r[:user_id], r[:path], r[:published_at_sec], r[:crossposted_at_sec],
       r[:reading_time], r[:cached_tag_list], r[:title], r[:user_idx]]
    end
    legacy_rl = lambda do
      items = rl_rows.map do |r|
        t = Time.at(r[:published_at_sec]).utc
        u = users[r[:user_idx]]
        tags = r[:cached_tag_list].split(", ")
        {
          id: r[:id], user_id: r[:user_id],
          reactable: {
            path: r[:path],
            readable_publish_date_string: t.year == current_year ? t.strftime("%b %-d") : t.strftime("%b %-d '%y"),
            reading_time: r[:reading_time],
            tag_list: tags,
            tags: tags.map { |tag| { name: tag } },
            title: r[:title],
            user: { name: u[:name], profile_image_90: u[:profile_image_90], username: u[:username] }
          }
        }
      end
      ActiveSupport::JSON.encode({ result: items, total: 120 }, escape_html_entities: true)
    end
    native_rl = lambda do
      ForemNative.serialize_search_reading_list_json(rl_flat, users_flat, 120, current_year, escape_html: true)
    end

    cm_rows = Array.new(60) do |i|
      {
        id: 5000 + i, reactions: i % 15, body: "Comment body ##{i} about Rails & <Rust>",
        has_hl: false, hl: nil, score: i * 2, sec: base_sec + (i * 60), millis: (i * 17) % 1000,
        title: "Article Title ##{i}", user_idx: i % 12
      }
    end
    cm_flat = cm_rows.flat_map do |r|
      [r[:id], r[:reactions], r[:body], r[:has_hl], r[:hl], r[:score], r[:sec], r[:millis], r[:title], r[:user_idx]]
    end
    legacy_cm = lambda do
      items = cm_rows.map do |r|
        t = Time.at(r[:sec]).utc
        u = users[r[:user_idx]]
        {
          id: "comment_#{r[:id]}",
          path: "/#{u[:username]}/comment/#{r[:id].to_s(26)}",
          public_reactions_count: r[:reactions],
          body_text: r[:body],
          class_name: "Comment",
          highlight: { body_text: [] },
          hotness_score: r[:score],
          published: true,
          published_at: "#{t.strftime('%Y-%m-%dT%H:%M:%S')}.#{r[:millis].to_s.rjust(3, '0')}Z",
          readable_publish_date_string: t.year == current_year ? t.strftime("%b %-d") : t.strftime("%b %-d '%y"),
          title: r[:title],
          user: { name: u[:name], profile_image_90: u[:profile_image_90], username: u[:username] }
        }
      end
      ActiveSupport::JSON.encode({ result: items }, escape_html_entities: true)
    end
    native_cm = lambda do
      ForemNative.serialize_search_comments_json(cm_flat, users_flat, current_year, escape_html: true)
    end

    tag_rows = Array.new(60) do |i|
      {
        id: 200 + i, name: "tag_#{i}", hotness_score: 1000 - i, supported: i.even?,
        summary: "Short summary for tag <#{i}> & friends", rules_html: "<p>Be kind & helpful</p>",
        bg: "#3b49df", has_badge: i.even?, badge_url: i.even? ? "/badges/#{i}.png" : nil
      }
    end
    tag_flat = tag_rows.flat_map do |r|
      [r[:id], r[:name], r[:hotness_score], r[:supported], r[:summary], r[:rules_html], r[:bg], r[:has_badge],
       r[:badge_url]]
    end
    legacy_tags = lambda do
      items = tag_rows.map do |r|
        {
          class_name: "Tag", id: r[:id], name: r[:name], hotness_score: r[:hotness_score],
          supported: r[:supported], short_summary: r[:summary], rules_html: r[:rules_html],
          bg_color_hex: r[:bg],
          badge: r[:has_badge] ? { badge_image: { url: r[:badge_url] } } : nil
        }
      end
      ActiveSupport::JSON.encode({ result: items }, escape_html_entities: true)
    end
    native_tags = -> { ForemNative.serialize_search_tags_json(tag_flat, escape_html: true) }

    [
      ["search reading_list (60 items)", legacy_rl, native_rl],
      ["search comments (60 items)", legacy_cm, native_cm],
      ["search tags (60 items)", legacy_tags, native_tags],
    ].each do |label, legacy_fn, native_fn|
      raise "Parity mismatch for #{label}!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Notifications article JSON serialization and bulk upsert SQL generation (1,000 followers)"
  task benchmark_notifications_bulk_upsert: :environment do
    require "active_support/json"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    follower_ids = (1..1_000).to_a
    now = Time.utc(2026, 11, 25, 18, 0, 0, 123_456)
    user_created = Time.utc(2023, 11, 14, 22, 13, 20, 123_000)
    art_updated = Time.utc(2026, 11, 25, 17, 59, 0, 45_000)
    art_published = Time.utc(2026, 11, 25, 17, 58, 0, 0)

    user_fields = [42, "Ada Lovelace", "ada", "/ada", "https://media2.dev.to/90/ada.png", 17,
                   user_created.tv_sec, user_created.nsec / 1_000_000]
    article_fields = [9001, "rust, ruby, performance", "O'Reilly's <Fast> & \"Clean\" 🚀 Guide",
                      "/ada/fast-and-clean", art_updated.tv_sec, art_updated.nsec / 1_000_000,
                      art_published.tv_sec, art_published.nsec / 1_000_000, "Nov 25", 5]
    org_fields = [7, "Forem Core", "forem", "/forem", "https://media2.dev.to/90/forem.png"]

    legacy_json_fn = lambda do
      ActiveSupport::JSON.encode(
        {
          user: {
            id: 42, class: { name: "User" }, name: "Ada Lovelace", username: "ada", path: "/ada",
            profile_image_90: "https://media2.dev.to/90/ada.png", comments_count: 17, created_at: user_created
          },
          article: {
            id: 9001, cached_tag_list_array: "rust, ruby, performance".split(", "),
            class: { name: "Article" }, title: "O'Reilly's <Fast> & \"Clean\" 🚀 Guide",
            path: "/ada/fast-and-clean", updated_at: art_updated, published_at: art_published,
            readable_publish_date: "Nov 25", reading_time: 5
          },
          organization: {
            id: 7, class: { name: "Organization" }, name: "Forem Core", slug: "forem",
            path: "/forem", profile_image_90: "https://media2.dev.to/90/forem.png"
          }
        },
        escape_html_entities: true,
      )
    end
    native_json_fn = -> { ForemNative.serialize_article_notification_json(user_fields, article_fields, org_fields) }

    raise "Notification JSON parity mismatch!" unless native_json_fn.call == legacy_json_fn.call

    # Simulates ActiveRecord InsertAll encoding json_data and quoting values per follower row.
    legacy_bulk_fn = lambda do
      ts = "'#{now.utc.strftime('%Y-%m-%d %H:%M:%S.%6N')}'"
      values = follower_ids.map do |uid|
        encoded = legacy_json_fn.call.gsub("'", "''")
        "(#{uid},9001,'Article',1,'Published','#{encoded}',#{ts},#{ts},#{ts})"
      end
      "INSERT INTO \"notifications\" (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"subforem_id\"," \
        "\"action\",\"json_data\",\"created_at\",\"notified_at\",\"updated_at\") VALUES #{values.join(',')}"
    end
    native_bulk_fn = lambda do
      ForemNative.build_article_notification_bulk_upsert_sql(
        follower_ids, "Article", 1, "Published", user_fields, article_fields, org_fields,
        now.tv_sec, now.usec
      )
    end

    [
      ["article notification JSON payload", legacy_json_fn, native_json_fn],
      ["1,000-follower bulk upsert SQL", legacy_bulk_fn, native_bulk_fn],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark ArticleActivity#recompute_all! rollup encoding and SQL generation"
  task benchmark_article_activity: :environment do
    require "active_support/json"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    isos = Array.new(90) { |i| (Date.new(2026, 1, 1) + i).iso8601 }
    domains = [
      nil, "google.com", "dev.to", "t.co", "github.com",
      "o'neil.example", "reddit.com", "news.ycombinator.com"
    ]
    page_view_rows = isos.flat_map.with_index do |iso, d_idx|
      domains.map.with_index do |domain, idx|
        [iso, domain, 5 + ((d_idx + idx) % 40), 120 + (idx * 15), 2 + (idx % 5)]
      end
    end
    reaction_rows = isos.map.with_index do |iso, d_idx|
      ids = Array.new(20) { |k| (d_idx * 100) + k + 1 }
      [iso, 20, 10, 4, 2, 1, 1, 2, ids]
    end
    comment_rows = isos.map.with_index { |iso, d_idx| [iso, 1 + (d_idx % 8)] }
    now = Time.utc(2026, 11, 25, 22, 0, 0, 123_456)

    legacy_rollup = lambda do
      pv, rf = ArticleActivity.legacy_page_views_and_referrers(page_view_rows)
      rx = ArticleActivity.legacy_reactions(reaction_rows)
      cm = comment_rows.to_h
      [
        JSON.generate(pv.as_json),
        JSON.generate(rx.as_json),
        JSON.generate(cm.as_json),
        JSON.generate(rf.as_json),
        pv.values.sum { |v| v["total"].to_i },
        rx.values.sum { |v| v["total"].to_i },
        cm.values.sum(&:to_i),
      ]
    end
    native_rollup = -> { ForemNative.article_activity_rollup_json(page_view_rows, reaction_rows, comment_rows) }

    raise "ArticleActivity rollup parity mismatch!" unless native_rollup.call == legacy_rollup.call

    legacy_sql = lambda do
      pv_json, rx_json, cm_json, rf_json, pv_tot, rx_tot, cm_tot = legacy_rollup.call
      quote = ->(s) { "'#{s.gsub("'", "''")}'" }
      ts = "'#{now.utc.strftime('%Y-%m-%d %H:%M:%S.%6N')}'"
      "UPDATE \"article_activities\" SET " \
        "\"daily_page_views\" = #{quote.call(pv_json)}::jsonb, " \
        "\"daily_reactions\" = #{quote.call(rx_json)}::jsonb, " \
        "\"daily_comments\" = #{quote.call(cm_json)}::jsonb, " \
        "\"daily_referrers\" = #{quote.call(rf_json)}::jsonb, " \
        "\"total_page_views\" = #{pv_tot}, \"total_reactions\" = #{rx_tot}, \"total_comments\" = #{cm_tot}, " \
        "\"last_aggregated_at\" = #{ts}, \"updated_at\" = #{ts} WHERE \"article_activities\".\"id\" = 42"
    end
    native_sql = lambda do
      ForemNative.article_activity_recompute_sql(42, page_view_rows, reaction_rows, comment_rows, now.to_i, now.usec)
    end

    [
      ["ArticleActivity rollup JSON (90 days x 8 domains)", legacy_rollup, native_rollup],
      ["ArticleActivity recompute SQL (90 days x 8 domains)", legacy_sql, native_sql],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { legacy_fn.call }
      rust_mem = MemoryProfiler.report { native_fn.call }
      puts "\n=== #{label} ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Article#update_score formula and BlackBox.article_hotness_score"
  task benchmark_article_score: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    now = Time.utc(2026, 11, 25, 18, 0, 0)
    published_at = now - 6.hours
    article_stub = Struct.new(:published_at, :crossposted_at, :score, :comment_score, :featured, :favorited_by_user_id,
                              :cached_tag_list) do
      def favorited? = favorited_by_user_id.present?
      def decorate = Struct.new(:cached_tag_list_array).new((cached_tag_list || "").split(", "))
    end.new(published_at, nil, 145, 32, true, 99, "ruby, rust, watercooler")

    legacy_hotness = -> { BlackBox.__send__(:legacy_article_hotness_score, article_stub, now) }
    native_hotness = -> { BlackBox.__send__(:native_article_hotness_score, article_stub, now) }
    raise "BlackBox hotness parity mismatch!" unless native_hotness.call == legacy_hotness.call

    score_inputs = [145.5, 0, -4.0, 2, 12, 1, 2, 0, 25, 5, 10, true, 500, 300, 10, 42]
    legacy_score = lambda do
      reaction_points, spam, user_rx, base_sub, feat, neg, notes, automod, badges, org_base, est, fav, max_s,
        user_max, base_s, comment_sum = score_inputs
      feat_adj = ([feat, 10].min + Math.log(feat + 1)).to_i
      neg_adj = neg.positive? ? -([neg, 3].min + Math.log(neg + 1)).to_i : 0
      badge_bonus = Math.sqrt(badges).to_i
      s = (reaction_points + spam + user_rx + base_sub + feat_adj + neg_adj + notes + automod + badge_bonus +
           org_base + est).to_i
      s = (s * 1.1).to_i + 10 if fav
      accepted_max = [max_s, user_max].min
      accepted_max = [max_s, user_max].max if accepted_max.zero?
      s = base_s if base_s.positive? && s < base_s
      s = accepted_max if accepted_max.positive? && s > accepted_max
      cs = accepted_max.positive? && accepted_max < comment_sum ? accepted_max : comment_sum
      [s, cs]
    end
    native_score = -> { ForemNative.article_update_score(score_inputs) }
    raise "Article score formula parity mismatch!" unless native_score.call == legacy_score.call

    [
      ["BlackBox.article_hotness_score", legacy_hotness, native_hotness],
      ["Article#update_score formula", legacy_score, native_score],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 100.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 100.times { native_fn.call } }
      puts "\n=== #{label} (100 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark StoriesController JSON-LD streaming (User, Organization, Article + nested Comments)"
  task benchmark_json_ld: :environment do
    require "active_support/json"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    user_url = "https://dev.to/ada"
    image_url = "https://media2.dev.to/dynamic/image/width=320/ada.png"
    user_desc = "Building fast Ruby & Rust systems <script>safe</script>."

    legacy_user = lambda do
      same_as = [
        "https://twitter.com/ada_tw",
        "https://github.com/ada_gh",
        "https://ada.dev/?a=1&b=2",
      ].compact_blank
      {
        "@context": "http://schema.org",
        "@type": "Person",
        mainEntityOfPage: { "@type": "WebPage", "@id": user_url },
        url: user_url,
        sameAs: same_as,
        image: image_url,
        name: "Ada <Lovelace>",
        description: user_desc
      }.compact_blank.to_json
    end
    native_user = lambda do
      ForemNative.serialize_user_json_ld(
        user_url, "ada_tw", "ada_gh", "https://ada.dev/?a=1&b=2",
        image_url, "Ada <Lovelace>", user_desc, escape_html_entities: true
      )
    end
    raise "User JSON-LD parity mismatch!" unless native_user.call == legacy_user.call

    org_url = "https://dev.to/forem"
    legacy_org = lambda do
      {
        "@context": "http://schema.org",
        "@type": "Organization",
        mainEntityOfPage: { "@type": "WebPage", "@id": org_url },
        url: org_url,
        image: image_url,
        name: "Forem & Co",
        description: "Open-source community platform <dev>."
      }.to_json
    end
    native_org = lambda do
      ForemNative.serialize_organization_json_ld(
        org_url, image_url, "Forem & Co", "Open-source community platform <dev>.",
        escape_html_entities: true
      )
    end
    raise "Organization JSON-LD parity mismatch!" unless native_org.call == legacy_org.call

    base_epoch = 1_772_323_200
    article_edited = Time.at(base_epoch + 3600).utc
    article_images = [
      "https://media2.dev.to/dynamic/image/width=1080,height=1080/cover.png",
      "https://media2.dev.to/dynamic/image/width=1280,height=720/cover.png",
      "https://media2.dev.to/dynamic/image/width=1600,height=900/cover.png",
    ]
    article_html = "<p>Streaming Schema.org JSON-LD directly in Rust &amp; Magnus.</p>\n" * 12
    article_fields = [
      9001, "https://dev.to/ada/fast-json-ld", article_images, "DEV Community",
      "https://media2.dev.to/dynamic/image/width=192/logo.png", "Fast JSON-LD & <Schema.org>",
      user_url, "Ada Lovelace", "2026-03-01T00:00:00Z", article_edited.tv_sec,
      30, article_html, 128
    ]

    comment_tree = Array.new(10) do |i|
      root_id = 1000 + i
      created_at = Time.at(base_epoch + (i * 120)).utc
      edited_at = i.even? ? Time.at(created_at.tv_sec + 300).utc : nil
      replies = Array.new(2) do |j|
        r_created = Time.at(created_at.tv_sec + ((j + 1) * 60)).utc
        {
          id: (root_id * 10) + j + 1,
          text: "<p>Reply #{j + 1} to root #{i} with &amp; <b>HTML</b>.</p>",
          author_name: "Responder #{j}",
          author_url: "https://dev.to/responder_#{j}",
          created_at: r_created,
          edited_at: nil,
          url: "https://dev.to/responder_#{j}/comment/#{(root_id * 10) + j + 1}",
          public_reactions_count: j + 1,
          ancestry: root_id.to_s
        }
      end
      {
        id: root_id,
        text: "<p>Root comment #{i} discussing Rust &amp; Ruby serialization.</p>",
        author_name: "Commenter #{i}",
        author_url: "https://dev.to/commenter_#{i}",
        created_at: created_at,
        edited_at: edited_at,
        url: "https://dev.to/commenter_#{i}/comment/#{root_id}",
        public_reactions_count: i + 3,
        ancestry: nil,
        replies: replies
      }
    end
    root_flat = []
    reply_flat = []
    comment_tree.each do |root|
      root_flat.push(
        root[:id], root[:text], root[:author_name], root[:author_url],
        root[:created_at].tv_sec, root[:edited_at]&.tv_sec, root[:url],
        root[:public_reactions_count], root[:ancestry], root[:replies].size
      )
      root[:replies].each do |reply|
        reply_flat.push(
          reply[:id], reply[:text], reply[:author_name], reply[:author_url],
          reply[:created_at].tv_sec, reply[:edited_at]&.tv_sec, reply[:url],
          reply[:public_reactions_count], reply[:ancestry]
        )
      end
    end

    build_comment = lambda do |c|
      created_iso = c[:created_at].iso8601
      data = {
        "@type": "Comment",
        "@id": "#comment-#{c[:id]}",
        text: c[:text],
        author: { "@type": "Person", name: c[:author_name], url: c[:author_url] },
        datePublished: created_iso,
        dateModified: c[:edited_at]&.iso8601 || created_iso,
        url: c[:url],
        interactionStatistic: [
          {
            "@type": "InteractionCounter",
            interactionType: "https://schema.org/LikeAction",
            userInteractionCount: c[:public_reactions_count]
          },
        ]
      }
      if c[:ancestry].present?
        data[:parentItem] = { "@type": "Comment", "@id": "#comment-#{c[:ancestry].split('/').last.to_i}" }
      end
      data
    end

    legacy_article = lambda do
      date_mod = article_edited.iso8601
      comments = comment_tree.map do |root|
        entry = build_comment.call(root)
        entry[:comment] = root[:replies].map { |reply| build_comment.call(reply) } if root[:replies].any?
        entry
      end
      {
        "@context": "http://schema.org",
        "@type": "Article",
        mainEntityOfPage: { "@type": "WebPage", "@id": article_fields[1] },
        url: article_fields[1],
        image: article_images,
        publisher: {
          "@context": "http://schema.org",
          "@type": "Organization",
          name: article_fields[3],
          logo: {
            "@context": "http://schema.org",
            "@type": "ImageObject",
            url: article_fields[4],
            width: "192",
            height: "192"
          }
        },
        headline: article_fields[5],
        author: { "@context": "http://schema.org", "@type": "Person", url: user_url, name: article_fields[7] },
        datePublished: article_fields[8],
        dateModified: date_mod,
        mainEntity: {
          "@type": "DiscussionForumPosting",
          "@id": "#article-discussion-9001",
          headline: article_fields[5],
          text: article_html,
          author: { "@type": "Person", name: article_fields[7], url: user_url },
          datePublished: article_fields[8],
          dateModified: date_mod,
          url: article_fields[1],
          interactionStatistic: [
            {
              "@type": "InteractionCounter",
              interactionType: "https://schema.org/CommentAction",
              userInteractionCount: 30
            },
            {
              "@type": "InteractionCounter",
              interactionType: "https://schema.org/LikeAction",
              userInteractionCount: 128
            },
          ],
          comment: comments
        }
      }.to_json
    end
    native_article = lambda do
      ForemNative.serialize_article_json_ld(article_fields, root_flat, reply_flat, escape_html_entities: true)
    end
    raise "Article JSON-LD parity mismatch!" unless native_article.call == legacy_article.call

    [
      ["User JSON-LD", legacy_user, native_user],
      ["Organization JSON-LD", legacy_org, native_org],
      ["Article + 30 Comments JSON-LD", legacy_article, native_article],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 10.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 10.times { native_fn.call } }
      puts "\n=== #{label} (10 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Articles::EnrichImageAttributes HTML scanning and rewriting vs Nokogiri"
  task benchmark_enrich_image_attributes: :environment do
    require "benchmark/ips"
    require "memory_profiler"
    require "nokogiri"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    selectors = Articles::EnrichImageAttributes::IMAGES_IN_LIQUID_TAGS_SELECTORS
    prose = "<p>Rust &amp; Ruby HTML pipelines eliminate unnecessary DOM allocations in Sidekiq workers.</p>\n" * 10
    mixed_html = Nokogiri::HTML.fragment(
      Array.new(5) do |i|
        "#{prose}<p><img src=\"https://cdn.example.com/photo-#{i}.#{i.even? ? 'png' : 'gif'}?w=800&amp;fit=crop\" " \
          "alt=\"img #{i}\"></p>\n" \
          "<div class=\"ltag__user\"><a href=\"/u#{i}\"><img src=\"https://cdn.example.com/u#{i}.png\"></a></div>\n"
      end.join,
    ).to_html
    liquid_only_html = Nokogiri::HTML.fragment(
      Array.new(6) do |i|
        "#{prose}<div class=\"ltag__twitter-tweet\"><p><img src=\"https://cdn.example.com/t#{i}.png\"></p></div>\n"
      end.join,
    ).to_html
    enrichments = Array.new(5) { |i| [800 + i, 600 + i, i.odd?] }

    legacy_extract_and_enrich = lambda do |html, specs|
      doc = Nokogiri::HTML.fragment(html)
      all_imgs = doc.css("img")
      imgs = all_imgs - doc.css(selectors)
      imgs.each_with_index do |img, idx|
        entry = specs[idx]
        next unless entry

        img["width"] = entry[0]
        img["height"] = entry[1]
        img["data-animated"] = true if entry[2]
      end
      imgs.any? ? doc.to_html : html
    end

    native_extract_and_enrich = lambda do |html, specs|
      srcs = ForemNative.extract_enrichable_image_srcs(html)
      srcs.empty? ? html : ForemNative.enrich_html_image_attributes(html, specs)
    end

    mixed_parity = native_extract_and_enrich.call(mixed_html, enrichments) ==
      legacy_extract_and_enrich.call(mixed_html, enrichments)
    raise "EnrichImageAttributes mixed HTML parity mismatch!" unless mixed_parity

    liquid_parity = native_extract_and_enrich.call(liquid_only_html, []) ==
      legacy_extract_and_enrich.call(liquid_only_html, [])
    raise "EnrichImageAttributes liquid-only HTML parity mismatch!" unless liquid_parity

    [
      ["Mixed HTML (5 regular + 5 liquid <img>)",
       -> { legacy_extract_and_enrich.call(mixed_html, enrichments) },
       -> { native_extract_and_enrich.call(mixed_html, enrichments) }],
      ["Liquid-Only HTML (6 liquid <img>, 0 enrichable)",
       -> { legacy_extract_and_enrich.call(liquid_only_html, []) },
       -> { native_extract_and_enrich.call(liquid_only_html, []) }],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 10.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 10.times { native_fn.call } }
      puts "\n=== #{label} (10 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby Nokogiri (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Notifications::Reactions and Notifications::NewComment JSON + SQL pipelines"
  task benchmark_notifications_reactions_comments: :environment do
    require "active_support/json"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    base_ts = Time.utc(2026, 11, 25, 18, 0, 0, 123_000)
    now = Time.utc(2026, 12, 1, 12, 0, 0, 456_789)

    users = Array.new(40) do |i|
      {
        id: 1000 + i,
        name: "Reactor #{i} <O'Connor>",
        username: "reactor_#{i}",
        profile_image_90: "https://media2.dev.to/u#{i}.png",
        comments_count: i * 3,
        created_at: base_ts + i.minutes
      }
    end
    users_flat = users.flat_map do |u|
      [u[:id], u[:name], u[:username], u[:profile_image_90], u[:comments_count], u[:created_at].tv_sec,
       u[:created_at].nsec / 1_000_000]
    end
    siblings = Array.new(100) do |i|
      {
        category: %w[like unicorn readinglist].sample(random: Random.new(i)),
        created_at: base_ts + (i * 15),
        user_idx: i % users.size
      }
    end
    siblings_flat = siblings.flat_map do |s|
      [s[:category], s[:created_at].tv_sec, s[:created_at].nsec / 1_000_000, s[:user_idx]]
    end
    reactable_fields = [9001, "Article", "/ada/fast-notifications", "Fast Notifications & <Rust>", "Article"]

    legacy_reaction_json = lambda do
      format_user = lambda do |u|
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
      {
        user: format_user.call(users[recent[:user_idx]]),
        reaction: {
          category: recent[:category],
          reactable_type: "Article",
          reactable_id: 9001,
          reactable: {
            path: "/ada/fast-notifications",
            title: "Fast Notifications & <Rust>",
            class: { name: "Article" }
          },
          aggregated_siblings: siblings.map do |s|
            { category: s[:category], created_at: s[:created_at], user: format_user.call(users[s[:user_idx]]) }
          end,
          updated_at: base_ts
        }
      }.to_json
    end
    native_reaction_json = lambda do
      ForemNative.serialize_reaction_notification_json(
        users_flat, siblings_flat, base_ts.tv_sec, base_ts.nsec / 1_000_000, reactable_fields
      )
    end
    raise "Reaction notification JSON parity mismatch!" unless native_reaction_json.call == legacy_reaction_json.call

    c_user_fields = [42, "Ada <L>", "ada", "/ada", "https://media2.dev.to/ada.png", 19, base_ts.tv_sec, 123]
    c_fields = [
      501, "/ada/comment/dt", "<p>Great post about <b>Rust</b> &amp; Postgres!</p>",
      base_ts.tv_sec, 123, base_ts.tv_sec, 123, "100/200", 2,
      9001, "Fast Notifications & <Rust>", "/ada/fast-notifications", "Article"
    ]
    ancestors = [
      { id: 100, title: "Root comment", path: "/u1/comment/3m", ancestry: nil, depth: 0, username: "u1", name: "U1" },
      { id: 200, title: "Child reply", path: "/u2/comment/7i", ancestry: "100", depth: 1, username: "u2", name: "U2" },
    ]
    ancestors_flat = ancestors.flat_map do |a|
      [a[:id], a[:title], a[:path], a[:ancestry], a[:depth], a[:username], a[:name]]
    end
    recipient_ids = (1..50).to_a

    legacy_comment_json = lambda do
      {
        user: {
          id: 42, class: { name: "User" }, name: "Ada <L>", username: "ada", path: "/ada",
          profile_image_90: "https://media2.dev.to/ada.png", comments_count: 19, created_at: base_ts
        },
        comment: {
          id: 501, class: { name: "Comment" }, path: "/ada/comment/dt",
          processed_html: "<p>Great post about <b>Rust</b> &amp; Postgres!</p>",
          created_at: base_ts, updated_at: base_ts, ancestry: "100/200", depth: 2,
          ancestors: ancestors.map do |a|
            { id: a[:id], title: a[:title], path: a[:path], ancestry: a[:ancestry], depth: a[:depth],
              user: { username: a[:username], name: a[:name] } }
          end,
          commentable: {
            id: 9001, title: "Fast Notifications & <Rust>", path: "/ada/fast-notifications",
            class: { name: "Article" }
          }
        }
      }.to_json
    end
    native_comment_json = lambda do
      ForemNative.serialize_comment_notification_json(c_user_fields, c_fields, ancestors_flat)
    end
    raise "Comment notification JSON parity mismatch!" unless native_comment_json.call == legacy_comment_json.call

    native_reaction_sql = lambda do
      ForemNative.build_reaction_notification_upsert_sql(
        "User", 7, 1, users_flat, siblings_flat, base_ts.tv_sec, 123, reactable_fields, now.tv_sec, now.usec
      )
    end
    native_comment_sql = lambda do
      ForemNative.build_comment_notification_bulk_upsert_sql(
        recipient_ids, "Comment", 1, c_user_fields, c_fields, ancestors_flat, now.tv_sec, now.usec
      )
    end

    [
      ["Reaction Notification JSON + Upsert SQL (100 siblings / 40 users)", legacy_reaction_json, native_reaction_sql],
      ["Comment Notification Bulk Upsert SQL (50 recipients / 2 ancestors)", legacy_comment_json, native_comment_sql],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 10.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 10.times { native_fn.call } }
      puts "\n=== #{label} (10 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark NewFollower, NewMention, Milestone, and NewBadgeAchievement notification pipelines"
  task benchmark_notifications_follow_mention_milestone_badge: :environment do
    require "active_support/json"
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    base_ts = Time.utc(2026, 11, 25, 18, 0, 0, 123_000)
    now = Time.utc(2026, 12, 1, 12, 0, 0, 456_789)

    followers = Array.new(5) do |i|
      {
        id: 100 + i, name: "Follower #{i} <Dev>", username: "follower_#{i}",
        profile_image_90: "https://media2.dev.to/f#{i}.png", comments_count: i * 2,
        created_at: base_ts + i.minutes
      }
    end
    followers_flat = followers.flat_map do |u|
      [u[:id], u[:name], u[:username], u[:profile_image_90], u[:comments_count], u[:created_at].tv_sec, 123]
    end
    format_user = lambda do |u|
      {
        id: u[:id], class: { name: "User" }, name: u[:name], username: u[:username],
        path: "/#{u[:username]}", profile_image_90: u[:profile_image_90],
        comments_count: u[:comments_count], created_at: u[:created_at]
      }
    end

    legacy_follower = lambda do
      { user: format_user.call(followers.first), aggregated_siblings: followers.map(&format_user) }.to_json
    end
    native_follower_json = -> { ForemNative.serialize_follower_notification_json(followers_flat, 0, 5) }
    raise "Follower JSON parity mismatch!" unless native_follower_json.call == legacy_follower.call

    native_follower_sql = lambda do
      ForemNative.build_follower_notification_upsert_sql(
        "User", 99, 501, false, followers_flat, 0, 5, now.tv_sec, now.usec
      )
    end

    art_fields = [
      9001, "rust, ruby, performance", "Fast <Notifications> & SQL", "/ada/fast",
      base_ts.tv_sec, 123, base_ts.tv_sec, 123, "Nov 25", 4
    ]
    legacy_milestone = lambda do
      {
        article: {
          id: 9001, cached_tag_list_array: %w[rust ruby performance], class: { name: "Article" },
          title: "Fast <Notifications> & SQL", path: "/ada/fast", updated_at: base_ts,
          published_at: base_ts, readable_publish_date: "Nov 25", reading_time: 4
        },
        gif_id: "gif123"
      }.to_json
    end
    native_milestone_json = -> { ForemNative.serialize_milestone_notification_json(art_fields, "gif123") }
    raise "Milestone JSON parity mismatch!" unless native_milestone_json.call == legacy_milestone.call

    native_milestone_sql = lambda do
      ForemNative.build_milestone_notification_insert_sql(
        42, 99, "Milestone::Reaction::64", art_fields, "gifA", "gifB", now.tv_sec, now.usec
      )
    end

    user_fields = [42, "Ada <L>", "ada", "/ada", "https://media2.dev.to/ada.png", 19, base_ts.tv_sec, 123]
    badge_fields = [7, "Great <work> & 'dedication'!", "4-Week Streak", "Posted 4 weeks", "https://cdn.example/b.png",
                    5]
    legacy_badge = lambda do
      {
        user: {
          id: 42, class: { name: "User" }, name: "Ada <L>", username: "ada", path: "/ada",
          profile_image_90: "https://media2.dev.to/ada.png", comments_count: 19, created_at: base_ts
        },
        badge_achievement: {
          badge_id: 7,
          rewarding_context_message: "Great <work> & 'dedication'!",
          badge: {
            title: "4-Week Streak", description: "Posted 4 weeks",
            badge_image_url: "https://cdn.example/b.png", credits_awarded: 5
          }
        }
      }.to_json
    end
    native_badge_json = -> { ForemNative.serialize_badge_achievement_notification_json(user_fields, badge_fields) }
    raise "BadgeAchievement JSON parity mismatch!" unless native_badge_json.call == legacy_badge.call

    native_badge_sql = lambda do
      ForemNative.build_badge_achievement_notification_insert_sql(
        42, 1234, user_fields, badge_fields, now.tv_sec, now.usec
      )
    end

    [
      ["Follower JSON + CTE Upsert SQL (5 siblings)", legacy_follower, native_follower_sql],
      ["Milestone JSON + Dual Insert SQL (User + Org)", legacy_milestone, native_milestone_sql],
      ["BadgeAchievement JSON + Insert SQL", legacy_badge, native_badge_sql],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 10.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 10.times { native_fn.call } }
      puts "\n=== #{label} (10 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Spam::Handler, Ai::PhishingSignupCheck, and Settings::RateLimit spam detection kernels"
  task benchmark_spam_detection: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    terms = ["free crypto", "buy backlinks", "forex signals", "instant loan", "gambling bonus"]
    sample_text = ("Building scalable Ruby & Rust web applications with clean architecture. " * 20).freeze
    html_links = Array.new(15) { |i| %(<p>See <a href="https://host#{i % 8}.example.com/path/#{i}">link</a></p>) }.join
    profile_bio = "Senior platform engineer writing about Rust, Ruby on Rails, Postgres, and distributed systems."

    legacy_terms = -> { Settings::RateLimit.__send__(:legacy_trigger_spam_for?, sample_text, terms) }
    native_terms = -> { ForemNative.spam_text_matches_any_term_ci(sample_text, terms) }
    raise "RateLimit parity mismatch!" unless native_terms.call == legacy_terms.call

    legacy_obf = -> { Ai::PhishingSignupCheck.__send__(:legacy_unicode_obfuscated?, sample_text) }
    native_obf = -> { ForemNative.spam_unicode_obfuscated(sample_text) }
    raise "unicode_obfuscated parity mismatch!" unless native_obf.call == legacy_obf.call

    legacy_norm = -> { Ai::PhishingSignupCheck.__send__(:legacy_normalize_obfuscated_text, sample_text) }
    native_norm = -> { ForemNative.spam_normalize_obfuscated_text(sample_text) }
    raise "normalize_obfuscated_text parity mismatch!" unless native_norm.call == legacy_norm.call

    legacy_domains = -> { Spam::Handler.__send__(:legacy_extract_all_domains_from, html_links, limit: 25) }
    native_domains = -> { ForemNative.spam_extract_html_link_domains(html_links, 25) }
    raise "extract_html_link_domains parity mismatch!" unless native_domains.call == legacy_domains.call

    legacy_profile = -> { Spam::Handler.__send__(:legacy_profile_spam_trigger_term_match?, profile_bio) }
    native_profile = -> { ForemNative.spam_profile_trigger_term_match(profile_bio) }
    raise "profile_spam_trigger_term_match parity mismatch!" unless native_profile.call == legacy_profile.call

    [
      ["RateLimit.trigger_spam_for?", legacy_terms, native_terms],
      ["PhishingSignupCheck.unicode_obfuscated? (ASCII)", legacy_obf, native_obf],
      ["PhishingSignupCheck.normalize_obfuscated_text (ASCII)", legacy_norm, native_norm],
      ["Spam::Handler.extract_all_domains_from (15 links)", legacy_domains, native_domains],
      ["Spam::Handler.profile_spam_trigger_term_match?", legacy_profile, native_profile],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 20.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 20.times { native_fn.call } }
      puts "\n=== #{label} (20 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark AgentPages path classification, Markdown normalization, and ad insertion kernels"
  task benchmark_agent_pages: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    paths = %w[/ben/my-post /api/v1/articles /assets/app.js /t/rust /sitemap-0.xml].freeze
    sample_md = <<~MD * 8
      ## Architecture Overview

      Watch {% youtube dQw4w9WgXcQ %} and check {% github forem/forem %} for details.

      Inline `{% youtube skip_me %}` stays literal#{'  '}
      while trailing spaces get cleaned.#{'   '}

      ```ruby
      {% cta https://example.com %} Literal {% endcta %}
      puts "hello"
      ```

      {% details Expand notes %}
      Hidden details content with\u00A0non-breaking space.
      {% enddetails %}

      {% cta https://dev.to/challenges %} Join Challenge {% endcta %}
    MD
    ad_md = "**Sponsored:** Build faster with Rust."
    sample_html = Array.new(12) do |i|
      "<p>Paragraph #{i} with &quot;quotes&quot; and &#39;ticks&#39; &amp; " \
        "<a href=\"https://example.com/#{i}?a=1&amp;b=2\">link</a>.</p>"
    end.join("\n\n")
    ad_html = "<aside data-forem-agent-ad=\"true\" data-ad-source=\"billboard\">\n<p>Sponsored</p>\n</aside>"

    legacy_paths = -> { paths.map { |p| AgentPages::Config.__send__(:legacy_excluded_path?, p) } }
    native_paths = -> { paths.map { |p| ForemNative.agent_pages_excluded_path(p) } }
    raise "excluded_path parity mismatch!" unless native_paths.call == legacy_paths.call

    legacy_norm = lambda do
      simplified = AgentPages::HtmlConverter.__send__(:legacy_simplify_liquid_tags, sample_md)
      AgentPages::HtmlConverter.__send__(:legacy_tidy_markdown, simplified)
    end
    native_norm = -> { ForemNative.agent_pages_normalize_markdown_body(sample_md) }
    raise "normalize_markdown_body parity mismatch!" unless native_norm.call == legacy_norm.call

    inserter = AgentPages::MarkdownInserter.new(sample_md, ad_md, placement: "after_paragraph:2")
    legacy_md_ad = -> { inserter.__send__(:legacy_insert) }
    native_md_ad = -> { ForemNative.agent_pages_insert_markdown_ad(sample_md, ad_md, 2) }
    raise "insert_markdown_ad parity mismatch!" unless native_md_ad.call == legacy_md_ad.call

    legacy_html_ad = lambda do
      fragment = Nokogiri::HTML5.fragment(sample_html)
      paragraphs = fragment.children.select { |n| n.element? && n.name == "p" && n.text.strip.present? }
      paragraphs[1].add_next_sibling("\n#{ad_html}\n")
      fragment.to_html.strip
    end
    native_html_ad = -> { ForemNative.agent_pages_insert_html_ad(sample_html, ad_html, 2) }
    raise "insert_html_ad parity mismatch!" unless native_html_ad.call == legacy_html_ad.call

    [
      ["AgentPages::Config.excluded_path? (5 paths)", legacy_paths, native_paths],
      ["AgentPages::HtmlConverter.normalize_markdown_body", legacy_norm, native_norm],
      ["AgentPages::MarkdownInserter#insert", legacy_md_ad, native_md_ad],
      ["AgentPages::SlimHtmlRenderer#insert_ad_html", legacy_html_ad, native_html_ad],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 20.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 20.times { native_fn.call } }
      puts "\n=== #{label} (20 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark RSS feed HTML sanitization and Article#plain_html highlight panel stripping"
  task benchmark_rss_sanitize: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    code_block = "<div class=\"highlight js-code-highlight\">" \
                 "<pre class=\"highlight ruby\"><code><span class=\"k\">def</span> foo(x); x + 1; " \
                 "<span class=\"k\">end</span></code></pre>" \
                 "<div class=\"highlight__panel js-actions-panel\">" \
                 "<div class=\"highlight__panel-action js-fullscreen-code-action\">" \
                 "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20px\" height=\"20px\" viewBox=\"0 0 24 24\">" \
                 "<title>Enter fullscreen mode</title><path d=\"M16 3h6v6\"></path></svg>" \
                 "</div></div></div>\n"
    plain_sample_html = <<~HTML * 6
      <h2>Section Heading</h2>
      <p>Hello <em>world</em> &amp; <a href="https://dev.to/guide" target="_blank" data-lang="en">guide</a> 🚀</p>
      <a href="#section"><h3>Anchor</h3></a>
      #{code_block}
      <ul>
      <li>Item 1</li>
      <li>Item 2</li>
      </ul>
    HTML
    sample_html = <<~HTML * 6
      <h2>Section Heading</h2>
      <p>Hello <em>world</em> &amp; <a href="https://dev.to/guide" target="_blank" data-lang="en">guide</a> 🚀</p>
      <a href="#section"><h3>Anchor</h3></a>
      #{code_block}
      <figure><picture><source srcset="x.webp"><img src="https://cdn.example.com/1.png" alt="Diagram" loading="lazy"></picture><figcaption>Caption</figcaption></figure>
      <table>
      <thead>
      <tr>
      <th>A</th>
      <th>B</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>1</td>
      <td>2</td>
      </tr>
      </tbody>
      </table>
    HTML

    sanitizer = Rails::HTML5::SafeListSanitizer.new
    scrubber = FeedMarkdownScrubber.new

    legacy_plain = lambda do
      doc = Nokogiri::HTML.fragment(plain_sample_html)
      doc.search(".highlight__panel").each(&:remove)
      doc.to_html(save_with: Nokogiri::XML::Node::SaveOptions::AS_HTML)
    end
    native_plain = -> { ForemNative.strip_highlight_panels(plain_sample_html) }
    raise "strip_highlight_panels parity mismatch!" unless native_plain.call == legacy_plain.call

    legacy_san = lambda do
      doc = Nokogiri::HTML.fragment(sample_html)
      doc.search(".highlight__panel").each(&:remove)
      sanitizer.sanitize(doc.to_html(save_with: Nokogiri::XML::Node::SaveOptions::AS_HTML), scrubber: scrubber).to_str
    end
    native_san = -> { ForemNative.sanitize_feed_html(sample_html) }
    raise "sanitize_feed_html parity mismatch!" unless native_san.call == legacy_san.call

    [
      ["Article#plain_html (strip_highlight_panels)", legacy_plain, native_plain],
      ["RSS Feed sanitize_feed_html (fused)", legacy_san, native_san],
    ].each do |label, legacy_fn, native_fn|
      ruby_mem = MemoryProfiler.report { 20.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 20.times { native_fn.call } }
      puts "\n=== #{label} (20 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark RenderedMarkdownScrubber, EmbedFriendlyScrubber, transcript, and allowlist HTML5 sanitizers"
  task benchmark_rendered_markdown_sanitize: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    rendered_sample = <<~HTML * 6
      <h2>Section Heading</h2>
      <p>Hello <strong>world</strong> &amp; <a href="https://dev.to/guide" rel="noopener" target="_blank">guide</a> 🚀</p>
      <div class="highlight"><pre class="highlight ruby" data-lang="ruby"><code class="highlight"><span class="k">def</span> <span class="nf">hi</span>; end</code></pre></div>
      <table><thead><tr><th style="text-align: left">A</th><th style="background: red; text-align: center" colspan="2">B</th></tr></thead><tbody><tr><td style="text-align: right">1</td><td>2</td><td>3</td></tr></tbody></table>
      <blockquote data-alert="note" data-alert-label="Note"><p>Callout</p></blockquote>
      <p><img src="https://media.dev.to/img.png" alt="Diagram" width="800" height="400" loading="lazy"></p>
    HTML

    embed_sample = <<~HTML * 6
      <div class="ltag_embed"><p class="lead">Embedded card</p></div>
      <div class="video-wrap"><iframe src="https://www.youtube.com/embed/abc" loading="lazy" allowfullscreen></iframe></div>
      <div class="highlight"><pre class="highlight js"><code class="highlight"><span class="kd">const</span> x = 1;</code></pre></div>
      <table><tbody><tr><td style="text-align: center" class="cell">ok</td></tr></tbody></table>
    HTML

    transcript_sample = <<~HTML * 6
      <h2 id="msg-1">Result</h2>
      <p>Summary with <a href="https://example.com" target="_blank" rel="noopener" data-drop="1">link</a> &amp; 🚀</p>
      <pre class="highlight ruby"><code><span class="k">def</span> <span class="nf">f</span>; <span class="agent-session-redacted">[REDACTED]</span>; end</code></pre>
      <div class="box"><svg><path d="M0 0"/></svg><span>ok</span></div>
    HTML

    sanitizer = Rails::HTML5::SafeListSanitizer.new
    rm_scrubber = RenderedMarkdownScrubber.new
    ef_scrubber = DetailsTag::EmbedFriendlyScrubber.new
    t_tags = AgentSessionRenderers::MarkdownRenderer::ALLOWED_TAGS
    t_attrs = AgentSessionRenderers::MarkdownRenderer::ALLOWED_ATTRS
    mp_tags = MarkdownProcessor::AllowedTags::MARKDOWN_PROCESSOR_DEFAULT
    mp_attrs = MarkdownProcessor::AllowedAttributes::MARKDOWN_PROCESSOR

    benchmarks = [
      [
        "RenderedMarkdownScrubber (sanitize_rendered_markdown)",
        -> { sanitizer.sanitize(rendered_sample, scrubber: rm_scrubber).to_str },
        -> { ForemNative.sanitize_rendered_markdown(rendered_sample) },
      ],
      [
        "EmbedFriendlyScrubber (sanitize_embed_friendly_markdown)",
        -> { sanitizer.sanitize(embed_sample, scrubber: ef_scrubber).to_str },
        -> { ForemNative.sanitize_embed_friendly_markdown(embed_sample) },
      ],
      [
        "Transcript SafeListSanitizer (sanitize_transcript_html)",
        -> { sanitizer.sanitize(transcript_sample, tags: t_tags, attributes: t_attrs).to_str },
        -> { ForemNative.sanitize_transcript_html(transcript_sample) },
      ],
      [
        "Custom Allowlist (sanitize_html_allowlist)",
        -> { sanitizer.sanitize(rendered_sample, tags: mp_tags, attributes: mp_attrs).to_str },
        -> { ForemNative.sanitize_html_allowlist(rendered_sample, mp_tags, mp_attrs) },
      ],
    ]

    benchmarks.each do |label, legacy_fn, native_fn|
      raise "#{label} parity mismatch!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 20.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 20.times { native_fn.call } }
      puts "\n=== #{label} (20 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark Comment & Article HTML save/validation kernels (shorten_urls, body_has_content, mentioned-user count)"
  task benchmark_comment_article_html: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    long_url = "https://www.example.com/articles/#{'x' * 60}?ref=forem"
    comment_with_urls = <<~HTML
      <p>Great post! Check out <a href="#{long_url}" rel="nofollow">#{long_url}</a> and <a href="https://dev.to">https://dev.to</a>.</p>
      <p>Thanks <a class="mentioned-user" href="/alice">@alice</a>!</p>
    HTML
    comment_no_links = "<p>Thanks for writing this clear breakdown! Very helpful.</p>\n"
    article_para = "<p>Paragraph with <strong>markdown</strong>, <code>don&#39;t</code>, " \
                   "and <a href=\"/x\">links</a>.</p>\n"
    article_html = "#{article_para * 160}" \
                   "<p>Shoutout to <a class=\"mentioned-user\" href=\"/alice\">@alice</a> and " \
                   "<a class=\"mentioned-user\" href=\"/bob\">@bob</a>!</p>\n"

    uri_regexp = Comment::URI_REGEXP
    legacy_strip = lambda do |url|
      copy = url.dup
      copy.sub!(%r{https://}, "") if copy.include?("https://")
      copy.sub!(%r{http://}, "") if copy.include?("http://")
      copy.sub!(/www./, "") if copy.include?("www.")
      copy = copy.truncate(37) unless copy.include?(" ")
      copy
    end
    legacy_shorten = lambda do |html|
      doc = Nokogiri::HTML.fragment(html)
      doc.css("a").each do |anchor|
        next if anchor.inner_html.include?("<img")

        urls = anchor.content.scan(uri_regexp).flatten
        anchor_content = anchor.content
        urls.each { |url| anchor_content.sub!(/#{Regexp.escape(url)}/, legacy_strip.call(url)) }
        anchor.inner_html = anchor.inner_html.sub(/#{Regexp.escape(anchor.content)}/, anchor_content)
      end
      doc.to_html
    end
    media_re = /<(img|iframe|video|audio|object|embed|script)(>|\s)/i
    full_sanitizer = Rails::HTML5::FullSanitizer.new
    legacy_has_content = lambda do |html|
      return true if html.match?(media_re)

      CGI.unescapeHTML(full_sanitizer.sanitize(html)).strip.present?
    end
    legacy_mentions = ->(html) { Nokogiri::HTML(html).css(".mentioned-user").size }

    benchmarks = [
      [
        "shorten_comment_urls (with long URLs)",
        -> { legacy_shorten.call(comment_with_urls) },
        -> { ForemNative.shorten_comment_urls(comment_with_urls) },
      ],
      [
        "shorten_comment_urls (no links)",
        -> { legacy_shorten.call(comment_no_links) },
        -> { ForemNative.shorten_comment_urls(comment_no_links) },
      ],
      [
        "comment_html_has_content",
        -> { legacy_has_content.call(comment_with_urls) },
        -> { ForemNative.comment_html_has_content(comment_with_urls) },
      ],
      [
        "count_mentioned_user_links (15 KB article)",
        -> { legacy_mentions.call(article_html) },
        -> { ForemNative.count_mentioned_user_links(article_html) },
      ],
    ]

    benchmarks.each do |label, legacy_fn, native_fn|
      raise "#{label} parity mismatch!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 50.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 50.times { native_fn.call } }
      puts "\n=== #{label} (50 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark SvgIconScrubber (sanitize_svg_icon, valid_svg_icon, svg_safe_attribute_value)"
  task benchmark_svg_icon_sanitize: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    repo_svgs = Dir[Rails.root.join("app/assets/images/twemoji/*.svg").to_s].first(25).map { |p| File.read(p) }
    raise "No repository SVG icons found!" if repo_svgs.empty?

    legacy_sanitize = lambda do |svg|
      fragment = Loofah.html5_fragment(svg)
      fragment.children.each { |child| child.remove unless child.element? && child.name == "svg" }
      fragment.scrub!(SvgIconScrubber.new)
      fragment.to_html.strip
    end
    legacy_valid = lambda do |svg|
      SvgIconScrubber.__send__(:legacy_valid_svg?, svg)
    end

    benchmarks = [
      [
        "sanitize_svg_icon (25 sidebar SVG icons)",
        -> { repo_svgs.map { |svg| legacy_sanitize.call(svg) } },
        -> { repo_svgs.map { |svg| ForemNative.sanitize_svg_icon(svg) } },
      ],
      [
        "valid_svg_icon (25 sidebar SVG icons)",
        -> { repo_svgs.map { |svg| legacy_valid.call(svg) } },
        -> { repo_svgs.map { |svg| ForemNative.valid_svg_icon(svg) } },
      ],
    ]

    benchmarks.each do |label, legacy_fn, native_fn|
      raise "#{label} parity mismatch!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 10.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 10.times { native_fn.call } }
      puts "\n=== #{label} (10 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark simple_format_html, sanitized_sidebar, and sanitize_comment_email"
  task benchmark_sidebar_email_sanitize: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    helpers = ActionController::Base.helpers
    sidebar_tags = MarkdownProcessor::AllowedTags::SIDEBAR
    plain_bio = "Staff engineer building fast Ruby and Rust web platforms.\nOpen source contributor."
    rich_bio = "Building <strong>Forem</strong> &amp; <a href=\"https://dev.to\">DEV</a>.\nShipping daily!"
    comment_html = <<~HTML
      <p>Great breakdown! Here is a <strong>quick note</strong> with <a href="https://dev.to/guide" class="link">docs</a>.</p>
      <p><span></span></p>
      <blockquote><p>Quoted <em>context</em></p></blockquote>
      <pre><code>puts 1 + 2</code></pre>
    HTML

    benchmarks = [
      [
        "sanitized_sidebar (plain profile field)",
        -> { helpers.sanitize(helpers.simple_format(plain_bio), tags: sidebar_tags).to_s },
        -> { ForemNative.sanitized_sidebar(plain_bio) },
      ],
      [
        "sanitized_sidebar (HTML profile field)",
        -> { helpers.sanitize(helpers.simple_format(rich_bio), tags: sidebar_tags).to_s },
        -> { ForemNative.sanitized_sidebar(rich_bio) },
      ],
      [
        "simple_format_html (event description)",
        -> { helpers.simple_format(plain_bio).to_s },
        -> { ForemNative.simple_format_html(plain_bio) },
      ],
      [
        "sanitize_comment_email (reply notification)",
        -> { helpers.sanitize(comment_html, scrubber: CommentEmailScrubber.new).to_s },
        -> { ForemNative.sanitize_comment_email(comment_html) },
      ],
    ]

    benchmarks.each do |label, legacy_fn, native_fn|
      raise "#{label} parity mismatch!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 50.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 50.times { native_fn.call } }
      puts "\n=== #{label} (50 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark AgentPages UA matching, ad HTML sanitization, and Slim HTML document assembly"
  task benchmark_agent_pages_routing_and_slim_html: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    human_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36"
    agent_ua = "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
    ad_html = '<div class="ad"><p>Try <strong>Forem</strong>: ' \
              '<a href="https://partner.example.com/offer?bb=7" onclick="evil()">Learn more</a></p>' \
              '<img src="https://cdn.example.com/logo.png" alt="Logo" width="120" height="40"></div>'
    doc = AgentPages::Document.new(
      title: "Building Fast Native Extensions in Rust & Ruby",
      canonical_url: "https://dev.to/ada/fast-rust-ruby",
      content_type: "article",
      description: "A deep dive into zero-copy Magnus FFI patterns.",
      published_at: Time.utc(2026, 5, 1, 12, 0, 0),
      updated_at: Time.utc(2026, 5, 1, 12, 0, 0),
      tags: %w[rust ruby performance],
      metadata: { author: "Ada Lovelace" },
      body_markdown: "First paragraph.\n\nSecond paragraph.\n\nThird paragraph.",
      comments_markdown: "Great writeup!",
      footer_markdown: "Published on DEV.",
      article: nil,
      organization: nil,
      page_record: nil,
      section: nil,
    )
    renderer = AgentPages::SlimHtmlRenderer.new(doc, preview: true)
    body_html = "<p>First paragraph.</p>\n\n<p>Second paragraph.</p>\n\n<p>Third paragraph.</p>"
    comments_html = "<p>Great writeup!</p>"
    footer_html = "<p>Published on DEV.</p>"

    benchmarks = [
      [
        "agent_pages_match_user_agent (human UA)",
        -> { AgentPages::AgentRegistry.__send__(:legacy_match_user_agent, human_ua)&.token },
        -> { ForemNative.agent_pages_match_user_agent(human_ua) || nil },
      ],
      [
        "agent_pages_match_user_agent (AI agent UA)",
        -> { AgentPages::AgentRegistry.__send__(:legacy_match_user_agent, agent_ua)&.token },
        -> { ForemNative.agent_pages_match_user_agent(agent_ua) || nil },
      ],
      [
        "agent_pages_sanitize_ad_html",
        -> { renderer.__send__(:legacy_sanitize_slim_html, ad_html) },
        -> { ForemNative.agent_pages_sanitize_ad_html(ad_html) },
      ],
      [
        "agent_pages_render_slim_html_document",
        -> { renderer.__send__(:legacy_render, body_html, comments_html, footer_html) },
        -> { renderer.__send__(:native_render, body_html, comments_html, footer_html) },
      ],
    ]

    benchmarks.each do |label, legacy_fn, native_fn|
      raise "#{label} parity mismatch!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 50.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 50.times { native_fn.call } }
      puts "\n=== #{label} (50 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark AgentPages HTML-to-Markdown conversion and fused HtmlFallbackBuilder extraction"
  task benchmark_agent_pages_html: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    unless ForemNative.available?
      puts "Compiling forem_native first..."
      Rake::Task["forem_native:compile"].invoke
    end

    sample_html = <<~HTML
      <!DOCTYPE html>
      <html>
        <head>
          <title>  Building Fast Native Extensions in Rust &amp; Ruby  </title>
          <meta name="description" content="  A deep dive into zero-copy Magnus FFI patterns &mdash; benchmarks included. ">
          <link rel="canonical" href=" https://dev.to/ada/fast-rust-ruby ">
        </head>
        <body>
          <header class="crayons-header"><nav><a href="/">Home</a><a href="/events">Events</a></nav></header>
          <div class="js-billboard-container"><div class="crayons-bb">Sponsored banner</div></div>
          <main>
            <h1><a class="anchor" href="#top">#</a>Building Fast Native Extensions</h1>
            <p>Intro with <strong>bold</strong>, <em>italic</em>, <del>legacy</del>, and <code>inline_code</code>.</p>
            <svg viewBox="0 0 24 24"><title>Icon</title><path d="M0 0h24v24H0z"/></svg>
            <div class="highlight-ruby"><pre><code>def greet(name)\n  puts "Hello, \#{name}!"\nend</code></pre></div>
            <blockquote><p>Measure first, then optimize hot CPU paths.</p></blockquote>
            <ol>
              <li><p>Parse once into a flat arena</p></li>
              <li><p>Strip chrome &amp; rewrite embeds</p></li>
              <li><p>Verify 100% differential parity</p></li>
            </ol>
            <table>
              <thead><tr><th>Pipeline</th><th>Speedup</th></tr></thead>
              <tbody><tr><td>HtmlConverter</td><td>25x+</td></tr></tbody>
            </table>
            <iframe src="https://example.com/embed_1">fallback</iframe>
            <script>console.log("telemetry")</script>
            <aside><p>Sidebar chrome</p></aside>
          </main>
          <footer class="crayons-footer"><p>Footer chrome</p></footer>
        </body>
      </html>
    HTML

    legacy_from_html = lambda do
      AgentPages::HtmlConverter.__send__(:legacy_from_html, sample_html, prefer_main_content: true)
    end
    native_from_html = -> { ForemNative.agent_pages_html_to_markdown(sample_html, prefer_main_content: true) }

    builder = AgentPages::Builders::HtmlFallbackBuilder.new(
      html: sample_html,
      canonical_url: "https://dev.to/fallback",
    )
    legacy_fallback = -> { builder.__send__(:legacy_extract) }
    native_fallback = -> { ForemNative.agent_pages_extract_html_fallback(sample_html) }

    [
      ["AgentPages::HtmlConverter.from_html", legacy_from_html, native_from_html],
      ["AgentPages::Builders::HtmlFallbackBuilder#extract", legacy_fallback, native_fallback],
    ].each do |label, legacy_fn, native_fn|
      raise "#{label} parity mismatch!" unless native_fn.call == legacy_fn.call

      ruby_mem = MemoryProfiler.report { 20.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 20.times { native_fn.call } }
      puts "\n=== #{label} (20 calls) ==="
      puts "Ruby: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Ruby (#{label})") { legacy_fn.call }
        x.report("Rust Magnus (#{label})") { native_fn.call }
        x.compare!
      end
    end
  end

  desc "Benchmark unified Rust SSR engine (compiled ActionView ERB vs complete ForemSsrHelper with DOM parity checks)"
  task benchmark_ssr: :environment do
    require "benchmark/ips"
    require "memory_profiler"

    orig_cache = Rails.cache
    orig_memoize = Flipper.memoizing?
    orig_randomness = InlineSvg::IdGenerator::Randomness.method(:call)
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    Flipper.memoize = true
    InlineSvg::IdGenerator::Randomness.define_singleton_method(:call) { "benchfixed" }

    fixture_dir = Rails.root.join("spec/fixtures/files/forem_native_ssr_legacy")
    compile_av = lambda do |source, identifier, locals = []|
      ActionView::Template.new(
        source,
        identifier,
        ActionView::Template.handler_for_extension(:erb),
        format: :html,
        locals: locals,
      )
    end
    normalize_dom = ->(html) { Nokogiri::HTML.fragment(html).to_html.gsub(/\s+/, " ").strip }

    if Settings::General.app_domain.blank?
      Settings::General.define_singleton_method(:app_domain) { "dev.local" }
    end
    Settings::General.define_singleton_method(:favicon_url) { "https://dev.local/favicon.ico" }
    Settings::General.define_singleton_method(:logo_png) { "https://dev.local/logo.png" }

    controller = StoriesController.new
    controller.request = ActionDispatch::TestRequest.create
    controller.response = ActionDispatch::TestResponse.new
    view = controller.view_context
    view.define_singleton_method(:user_signed_in?) { false }
    view.define_singleton_method(:internal_navigation?) { false }
    view.define_singleton_method(:embedded_view?) { false }
    view.define_singleton_method(:current_page?) { |*_args| false }
    view.define_singleton_method(:view_class) { "stories stories-show articletag-rust" }
    view.define_singleton_method(:current_page) { "stories-show" }
    view.define_singleton_method(:controller_name) { "stories" }
    view.define_singleton_method(:is_root_subforem?) { false }
    view.define_singleton_method(:preload_links_header) { false }
    view.define_singleton_method(:feature_flag_enabled?) { |_flag| false }
    view.define_singleton_method(:i18n_translations_data_attribute) { "{&quot;en&quot;:{}}".html_safe }
    view.define_singleton_method(:enabled_global_feature_flags) { "community_favorites" }
    view.define_singleton_method(:social_authentication_links_for) { |_user| [] }
    view.define_singleton_method(:any_hidden_negative_comments?) { |_art| false }
    view.define_singleton_method(:has_vid?) { |_art| false }
    view.define_singleton_method(:comment_cue_enabled?) { |_art| false }
    view.define_singleton_method(:structured_data_json) { |_data| "{}" }

    layout_footer = "<footer>Footer</footer>".html_safe
    layout_msb = "<aside id=\"msb\"></aside>".html_safe
    view.define_singleton_method(:render) do |*args, &blk|
      case args.first
      when "layouts/main_side_bar" then layout_msb
      when "layouts/footer" then layout_footer
      when "layouts/signup_modal" then "".html_safe
      else super(*args, &blk)
      end
    end

    # 1. Billboard (`shared/_billboard` + `shared/_billboard_header`)
    org = Organization.new(id: 9, name: "Forem Team", slug: "forem")
    org.define_singleton_method(:profile_image_url_for) { |length: 64| "https://media2.dev.to/org-#{length}.png" }
    org.define_singleton_method(:path) { "/forem" }

    billboard = Billboard.new(
      id: 42,
      placement_area: "sidebar_left",
      template: "authorship_box",
      color: "#3b49df",
      type_of: "community",
      organization_id: 9,
      processed_html: "<div class=\"bb-inner\"><p>Build fast web apps with Forem &amp; Rust!</p></div>",
    )
    billboard.association(:organization).target = org
    billboard.define_singleton_method(:processed_html_final) { processed_html }
    billboard.define_singleton_method(:minimized_processed_html) { nil }

    bb_tpl = compile_av.call(
      fixture_dir.join("shared_billboard.erb.txt").read,
      "legacy_shared_billboard",
      %i[billboard data_context_type hidden_by_default viewer_country anonymous_tracking_allowed],
    )
    bb_locals = {
      billboard: billboard,
      data_context_type: "home",
      hidden_by_default: false,
      viewer_country: "US",
      anonymous_tracking_allowed: true
    }
    bb_legacy = -> { bb_tpl.render(view, bb_locals).to_s }
    bb_native = lambda do
      view.render_native_billboard(
        billboard,
        data_context_type: "home",
        hidden_by_default: false,
        viewer_country: "US",
        anonymous_tracking_allowed: true,
      ).to_s
    end

    # 2. Application Layout (`layouts/application` + `_styles` + `_top_bar` + `_logo` + `_hamburger`)
    # rubocop:disable Rails/OutputSafety
    layout_body = "<main id=\"main-content\">#{'<p>Article body paragraph.</p>' * 20}</main>".html_safe
    # rubocop:enable Rails/OutputSafety
    layout_meta = "<link rel=\"canonical\" href=\"https://dev.to/alice/macro-rust-ssr-101\" />".html_safe
    layout_src = fixture_dir.join("layouts_application.erb.txt").read
      .gsub(/<% cache\("main-side-bar-.*?do %>/m, "<% if true %>")
      .gsub(/<% memory_first_fragment_cache\("footer-and-signup-modal-.*?do %>/m, "<% if true %>")
    layout_tpl = compile_av.call(layout_src, "legacy_application_layout")
    layout_yield = lambda do |slot = nil|
      case slot
      when :title then "Macro Rust SSR Architecture - DEV Community".html_safe
      when :page_meta then layout_meta
      when :audio then "".html_safe
      else layout_body
      end
    end
    msb_html = Subforem.cached_discoverable_ids.any? ? layout_msb : ""
    layout_legacy = -> { layout_tpl.render(view, {}, &layout_yield).to_s }
    layout_native = lambda do
      view.render_native_application_layout(
        title_html: "Macro Rust SSR Architecture - DEV Community",
        page_meta_html: layout_meta,
        audio_html: "",
        body_content_html: layout_body,
        main_side_bar_html: msb_html,
        nav_menu_html: "",
        footer_and_signup_modal_html: "#{layout_footer}\n<div id=\"cookie-consent\"></div>",
        subforem_selection_modal_html: "",
      ).to_s
    end

    # 3 & 4. Article Actions + Full Article Show (`articles/_actions` & `articles/show`)
    author = User.new(
      id: 7,
      name: "Alice Dev",
      username: "alice",
      twitter_username: "alicedev",
      created_at: Time.utc(2024, 1, 1),
    )
    author.define_singleton_method(:profile_image_url_for) { |length: 90| "https://media2.dev.to/alice-#{length}.png" }
    author.define_singleton_method(:path) { "/alice" }
    author.define_singleton_method(:spam?) { false }
    author.define_singleton_method(:trusted?) { true }
    author.define_singleton_method(:cached_role_names) { [] }
    author.define_singleton_method(:tag_line) { "Building Forem in Rust & Ruby" }
    author.define_singleton_method(:badge_achievements_count) { 8 }
    author.association(:setting).target = Users::Setting.new(brand_color1: "#3b49df", display_email_on_profile: false)
    author.association(:profile).target = Profile.new(
      user: author,
      location: "New York, NY",
      website_url: "https://alice.dev",
      summary: "Building Forem in Rust & Ruby",
    )
    author_profile = author.profile.decorate
    author_profile.define_singleton_method(:ui_attributes_for) do |area:|
      area == :header ? { "work" => "Principal Engineer at Forem", "education" => "B.S. Computer Science" } : {}
    end

    article = Article.new(
      id: 101,
      user_id: 7,
      title: "Macro Rust SSR Architecture in Forem",
      slug: "macro-rust-ssr-101",
      path: "/alice/macro-rust-ssr-101",
      description: "How we unified hot Rails ERB templates in pure Rust.",
      cached_tag_list: "rust, ruby, performance",
      published: true,
      published_at: Time.utc(2026, 11, 10, 15, 0, 0),
      type_of: "full_post",
      show_comments: true,
      public_reactions_count: 14,
      comments_count: 24,
      body_markdown: "Hello world\n\n" * 40,
      processed_html: "<p>Hello world paragraph with <strong>bold</strong> and <code>code</code>.</p>\n" * 15,
      cached_user_name: "Alice Dev",
      cached_user_username: "alice",
    )
    article.association(:user).target = author
    dec_article = article.decorate
    dec_article.define_singleton_method(:article_notices_count) { 0 }
    dec_article.define_singleton_method(:cached_user) { author }
    dec_article.define_singleton_method(:processed_canonical_url) { "https://dev.to/alice/macro-rust-ssr-101" }
    dec_article.define_singleton_method(:description_and_tags) { description }
    dec_article.define_singleton_method(:title_for_metadata) { title }
    dec_article.define_singleton_method(:skip_indexing?) { false }
    dec_article.define_singleton_method(:has_recent_comment_activity?) { false }
    dec_article.define_singleton_method(:ai_disclosed?) { false }
    dec_article.define_singleton_method(:co_author_ids) { [] }
    dec_article.define_singleton_method(:cached_tag_list_array) { %w[rust ruby performance] }
    dec_article.define_singleton_method(:username) { "alice" }
    dec_article.define_singleton_method(:main_image) { "https://media2.dev.to/cover.png" }
    dec_article.define_singleton_method(:main_image_height) { 420 }
    dec_article.define_singleton_method(:video) { nil }
    dec_article.define_singleton_method(:video_state) { nil }
    dec_article.define_singleton_method(:language) { "en" }
    dec_article.define_singleton_method(:crossposted_at) { nil }
    dec_article.define_singleton_method(:edited_at) { nil }
    dec_article.define_singleton_method(:scheduled?) { false }
    dec_article.define_singleton_method(:current_state_path) { "/alice/macro-rust-ssr-101" }
    dec_article.define_singleton_method(:comment_template) { nil }
    dec_article.define_singleton_method(:any_comments_hidden) { false }
    dec_article.define_singleton_method(:collection) { nil }
    dec_article.define_singleton_method(:canonical_url) { "https://dev.to/alice/macro-rust-ssr-101" }

    view.instance_variable_set(:@article, dec_article)
    view.instance_variable_set(:@user, author)
    view.instance_variable_set(:@user_is_spam, false)
    view.instance_variable_set(:@organization, nil)
    view.instance_variable_set(:@story_show, true)
    view.instance_variable_set(:@comments_count, 24)
    view.instance_variable_set(:@comments_order, "top")
    view.instance_variable_set(:@comment, Comment.new)
    view.instance_variable_set(:@comments_to_show_count, 10)
    view.instance_variable_set(:@profile, author_profile)
    view.instance_variable_set(:@article_json_ld, {})
    view.instance_variable_set(:@context_note, nil)
    view.instance_variable_set(:@discussion_lock, nil)
    view.instance_variable_set(:@body_notices, [])
    view.instance_variable_set(:@discussion_notices, [])
    view.instance_variable_set(:@collection_articles, [])
    view.instance_variable_set(:@pinned_article_id, nil)
    preloaded_colors = view.__send__(:preloaded_tag_colors)
    %w[rust ruby performance].each { |t| preloaded_colors[t] = { background: "#dea584", color: "#000000" } }

    actions_tpl = compile_av.call(
      fixture_dir.join("articles_actions.erb.txt").read,
      "legacy_articles_actions",
      %i[article comments_count],
    )
    actions_legacy = -> { actions_tpl.render(view, { article: dec_article, comments_count: 24 }).to_s }
    actions_native = -> { view.render_native_article_actions(dec_article, comments_count: 24).to_s }

    # rubocop:disable Rails/OutputSafety
    sticky_card_html = "<div class=\"crayons-card crayons-card--secondary\">" \
                       "<header class=\"crayons-card__header\"><h3>More</h3></header></div>".html_safe
    # rubocop:enable Rails/OutputSafety
    sticky_src = fixture_dir.join("articles_sticky_nav.erb.txt").read
      .sub(%r{<% cache\("article-sticky-nav-articles-.*^  <% end %>\n</div>}m,
           "<%= sticky_nav_articles_html %>\n</div>")
    sticky_tpl = compile_av.call(sticky_src, "legacy_sticky_nav", %i[sticky_nav_articles_html])
    article_show_src = fixture_dir.join("articles_show.erb.txt").read
      .sub(/\A.*?<% unless @article\.type_of == "fullscreen_embed" %>/m, "")
      .sub(%r{<% else %>\s*<%= render "articles/fullscreen_embed" %>\s*<% end %>\s*\z}m, "")
      .gsub(%r{<%= render "articles/actions"[^%]*%>}, "<%= legacy_actions_html %>")
      .gsub(%r{<%= render "articles/sticky_nav"[^%]*%>}, "<%= legacy_sticky_html %>")
    article_show_tpl = compile_av.call(
      article_show_src,
      "legacy_article_show",
      %i[legacy_actions_html legacy_sticky_html],
    )
    article_show_legacy = lambda do
      article_show_tpl.render(
        view,
        {
          legacy_actions_html: actions_tpl.render(view, { article: dec_article, comments_count: 24 }),
          legacy_sticky_html: sticky_tpl.render(view, { sticky_nav_articles_html: sticky_card_html })
        },
      ).to_s
    end
    article_show_native = lambda do
      view.render_native_article_show(
        body_notices: [],
        discussion_notices: [],
        comment_trees_html: "",
        sticky_nav_articles_html: sticky_card_html,
        bottom_content_mode: 2,
        bottom_content_html: "",
        moderation_modals_html: "",
        hide_comments_modal_html: "",
      ).to_s
    end

    # 5. User Profile Header + Metadata + 8 Badges (`users/show`)
    badges = (1..8).each_with_object({}) do |i, acc|
      b = Badge.new(id: i, title: "Badge #{i}", description: "Earned badge #{i}",
                    badge_image: "https://media2.dev.to/b#{i}.png")
      b.define_singleton_method(:badge_image_url) { "https://media2.dev.to/b#{i}.png" }
      ba = BadgeAchievement.new(id: i, badge: b, user: author)
      acc[b] = i == 1 ? [ba, ba] : [ba]
    end
    view.instance_variable_set(:@grouped_badges, badges)
    user_header_tpl = compile_av.call(fixture_dir.join("users_show_header.erb.txt").read, "legacy_user_header")
    u_legacy = -> { user_header_tpl.render(view, {}).to_s }
    u_native = -> { view.render_native_user_profile_header(author, author_profile, grouped_badges: badges).to_s }

    workloads = [
      ["SSR Billboard (shared/_billboard + _billboard_header)", bb_legacy, bb_native],
      ["SSR Application Layout (layouts/application shell)", layout_legacy, layout_native],
      ["SSR Article Actions (articles/_actions)", actions_legacy, actions_native],
      ["SSR Full Article Show (articles/show end-to-end)", article_show_legacy, article_show_native],
      ["SSR User Profile Header + 8 Badges (users/show)", u_legacy, u_native],
    ]

    # Verify DOM parity & byte sizes right before benchmarking each workload
    fixed_time = Time.utc(2026, 12, 15, 12, 0, 0)
    workloads.each do |label, legacy_fn, native_fn|
      orig_time_current = Time.method(:current)
      begin
        Time.define_singleton_method(:current) { fixed_time }
        legacy_html = legacy_fn.call
        native_html = native_fn.call
      ensure
        Time.define_singleton_method(:current, &orig_time_current)
      end
      matched = normalize_dom.call(legacy_html) == normalize_dom.call(native_html)
      puts "\n=== #{label} (50 calls) ==="
      puts "Parity check: legacy=#{legacy_html.bytesize} B, native=#{native_html.bytesize} B, dom_match=#{matched}"
      raise "DOM parity mismatch for #{label}!" unless matched

      ruby_mem = MemoryProfiler.report { 50.times { legacy_fn.call } }
      rust_mem = MemoryProfiler.report { 50.times { native_fn.call } }
      puts "Compiled AV ERB: #{ruby_mem.total_allocated} objs (#{ruby_mem.total_allocated_memsize} B) " \
           "vs ForemSsrHelper + Rust: #{rust_mem.total_allocated} objs (#{rust_mem.total_allocated_memsize} B)"
      Benchmark.ips do |x|
        x.config(time: 2, warmup: 1)
        x.report("Compiled AV ERB (#{label})") { legacy_fn.call }
        x.report("ForemSsrHelper + Rust (#{label})") { native_fn.call }
        x.compare!
      end
    end
  ensure
    Rails.cache = orig_cache if defined?(orig_cache) && orig_cache
    Flipper.memoize = orig_memoize if defined?(orig_memoize)
    if defined?(orig_randomness) && orig_randomness
      InlineSvg::IdGenerator::Randomness.define_singleton_method(:call, &orig_randomness)
    end
  end
end
# rubocop:enable Metrics/BlockLength
