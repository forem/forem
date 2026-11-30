require "fileutils"
require "i18n/tasks"
require "prism"
require "tmpdir"

# Speeds up the read-only i18n-tasks audit by pre-filtering files and ERB tags
# without translation calls, parsing Ruby files via masked Prism slices instead
# of running whitequark/parser over entire unrelated files (falling back to the
# full-file scan whenever receiverless calls, heredocs, overlapping ranges, or
# non-monotonic AST visitation order could change resolution or ordering), and
# memoizing the immutable used_tree across locales.
module I18nSpecScanners
  CALL_NAMES = %i[t t! translate translate!].freeze
  AST_MATCHER_HINT = /\b(?:default_i18n_subject|human_attribute_name|model_name\s*\.\s*human)\b/
  TRANSLATION_HINT = /
    I18n\s*\.\s*t(?:ranslate)?!? |
    \b(?:t|translate)!?(?:\s|[('":%<]) |
    \b(?:default_i18n_subject|human_attribute_name|model_name\s*\.\s*human)\b |
    i18n-tasks-use
  /x

  class RubyAstScanner < I18n::Tasks::Scanners::RubyAstScanner
    protected

    def scan_file(path)
      source = read_file(path)
      return [] unless TRANSLATION_HINT.match?(source)
      return super if source.include?("i18n-tasks-use") || AST_MATCHER_HINT.match?(source)

      nodes = extract_i18n_nodes(source)
      return super if nodes.nil?
      return [] if nodes.empty?

      masked = mask_non_i18n_source(source, nodes)
      return super if masked.nil?

      ast = @parser.tap(&:reset).parse(make_buffer(path, masked))
      return super if ast.nil?

      restore_occurrence_lines(ast_to_occurences(ast), source)
    rescue Parser::SyntaxError
      super
    end

    private

    # Walks Prism's AST in whitequark/parser visitation order and collects
    # explicit `I18n.t`/`I18n.translate` calls safe for masked slicing.
    # Returns nil to fall back to the full-file scan whenever:
    # - Prism reports a parse error,
    # - a receiverless `t`/`translate` call appears (including nested inside a
    #   matched call), since relative keys resolve via the enclosing `def` under
    #   any `relative_roots`,
    # - a matched call contains `<<` (heredoc body extends past `node.location`),
    # - or traversal order is non-monotonic or ranges overlap/touch (covering
    #   modifier `if`/`unless`/`while`/`until`, post-condition `begin..end`,
    #   prefix `unless ... else`, and heredoc arguments preceding later args).
    def extract_i18n_nodes(source)
      parsed = Prism.parse(source)
      return if parsed.failure?

      nodes = []
      prev_end = 0
      stack = [parsed.value]
      while (node = stack.pop)
        if node.is_a?(Prism::CallNode) && CALL_NAMES.include?(node.name) && i18n_receiver?(node.receiver)
          return if node.receiver.nil? || contains_receiverless_call?(node)

          location = node.location
          return if nodes.any? && location.start_offset <= prev_end
          return if location.slice.include?("<<")

          nodes << node
          prev_end = location.end_offset
          next
        end

        children = if node.is_a?(Prism::UnlessNode) && node.else_clause
                     # whitequark/parser represents `unless c; body; else; alt; end`
                     # as `s(:if, c, alt, body)`, visiting the else branch first.
                     [node.predicate, node.else_clause, node.statements].compact
                   else
                     node.compact_child_nodes
                   end
        stack.concat(children.reverse)
      end

      nodes
    end

    def contains_receiverless_call?(root)
      stack = root.compact_child_nodes
      while (child = stack.pop)
        return true if child.is_a?(Prism::CallNode) && child.receiver.nil? && CALL_NAMES.include?(child.name)

        stack.concat(child.compact_child_nodes)
      end
      false
    end

    def mask_non_i18n_source(source, nodes)
      masked = +""
      cursor = 0
      index = 0
      while index < nodes.length
        location = nodes[index].location
        gap = source.byteslice(cursor, location.start_offset - cursor).gsub(/[^\r\n]/, " ")
        if index.positive? && gap.index("\n").nil?
          space_idx = gap.index(" ")
          return if space_idx.nil?

          gap[space_idx] = ";"
        end
        masked << gap << location.slice
        cursor = location.end_offset
        index += 1
      end
      masked
    end

    def restore_occurrence_lines(occurrences, source)
      return occurrences if occurrences.empty?

      lines = source.split(/\r?\n/, -1)
      occurrences.map do |key, occ|
        [
          key,
          I18n::Tasks::Scanners::Results::Occurrence.new(
            path: occ.path,
            pos: occ.pos,
            line_num: occ.line_num,
            line_pos: occ.line_pos,
            line: lines[occ.line_num - 1],
            raw_key: occ.raw_key,
            default_arg: occ.default_arg,
          ),
        ]
      end
    end

    def i18n_receiver?(receiver)
      return true if receiver.nil?
      return receiver.name == :I18n if receiver.is_a?(Prism::ConstantReadNode)

      receiver.is_a?(Prism::ConstantPathNode) && receiver.parent.nil? && receiver.name == :I18n
    end
  end

  class ErbAstScanner < I18n::Tasks::Scanners::ErbAstScanner
    def initialize(**args)
      super
      @skip_erb_tag_pruning = false
    end

    protected

    def scan_file(path)
      source = read_file(path)
      return [] unless source.include?("<%") && TRANSLATION_HINT.match?(source)

      @skip_erb_tag_pruning = source.include?("i18n-tasks-use")
      super
    ensure
      @skip_erb_tag_pruning = false
    end

    private

    def handle_code(buffer, code, start, stop)
      return super if @skip_erb_tag_pruning || TRANSLATION_HINT.match?(code)

      [nil, []]
    end
  end

  class Task < I18n::Tasks::BaseTask
    # missing_used_forest iterates every locale and calls used_tree(strict: true)
    # repeatedly without caching; memoize the immutable tree per argument tuple.
    def used_tree(key_filter: nil, strict: nil, include_raw_references: false)
      @used_tree_cache ||= {}
      cache_key = [key_filter, strict?(strict), include_raw_references]
      @used_tree_cache[cache_key] ||= super
    end

    def scanner(strict: nil)
      (@scanner ||= {})[strict?(strict)] ||= begin
        shared_options = search_config.dup
        shared_options.delete(:scanners)
        shared_options[:strict] = strict unless strict.nil?

        scanners = search_config[:scanners].map do |(class_name, args)|
          scanner_class = case class_name.delete_prefix("::")
                          when "I18n::Tasks::Scanners::RubyAstScanner" then RubyAstScanner
                          when "I18n::Tasks::Scanners::ErbAstScanner" then ErbAstScanner
                          else ActiveSupport::Inflector.constantize(class_name)
                          end
          scanner_class.new(
            config: merge_scanner_configs(shared_options, args || {}),
            file_finder_provider: caching_file_finder_provider,
            file_reader: caching_file_reader,
          )
        end

        I18n::Tasks::Scanners::ScannerMultiplexer.new(scanners: scanners)
      end
    end
  end

  def self.task
    @task ||= Task.new
  end
end

RSpec.describe I18n do
  # Share a single read-only task instance across examples so locale YAML files
  # are loaded and parsed once instead of once per example.
  let(:i18n) { I18nSpecScanners.task }
  let(:missing_keys) { i18n.missing_keys }
  let(:inconsistent_interpolations) { i18n.inconsistent_interpolations }

  def details(keys)
    keys.leaves.map do |node|
      { key: node.full_key, file: node.data[:path] }
    end
  end

  it "does not have missing keys" do
    expect(missing_keys).to be_empty,
                            "Missing #{missing_keys.leaves.count} i18n keys\n #{details(missing_keys)}"
  end

  it "does not have inconsistent interpolations" do
    error_message = "#{inconsistent_interpolations.leaves.count} i18n keys have inconsistent interpolations.\n" \
                    "Run `i18n-tasks check-consistent-interpolations' to show them"
    expect(inconsistent_interpolations).to be_empty, error_message
  end

  describe "scanner parity" do
    def key_snapshots(scanner)
      scanner.keys.map do |key_occurrences|
        [
          key_occurrences.key,
          key_occurrences.occurrences.map do |occ|
            [occ.path, occ.pos, occ.line_num, occ.line_pos, occ.line, occ.raw_key, occ.default_arg]
          end,
        ]
      end
    end

    it "matches default scanners on UTF-8 CRLF, relative helper keys, heredocs, unless/else, modifiers, and matchers" do
      Dir.mktmpdir do |dir|
        helpers_dir = File.join(dir, "app", "helpers")
        FileUtils.mkdir_p(helpers_dir)

        File.binwrite(
          File.join(dir, "utf8_crlf.rb"),
          "# café — naïve\r\n" \
          "label = \"héllo\" + I18n.t(\"first.key\") + I18n.t(\"second.key\")\r\n" \
          "I18n.t(\"third.key\", default: \"Défault\")\r\n",
        )
        File.write(
          File.join(dir, "ordering.rb"),
          <<~RUBY,
            I18n.t("audit_ui.label") if I18n.t("audit_ui")
            I18n.t("audit_ui.unless_label") unless I18n.t("audit_ui.unless_cond")
            unless ready
              I18n.t("branch_ui.label")
            else
              I18n.t("branch_ui")
            end
            begin
              I18n.t("loop_ui.label")
            end while I18n.t("loop_ui")
            I18n.t("sibling.one"); I18n.t("sibling.two")
          RUBY
        )
        File.write(
          File.join(dir, "heredocs.rb"),
          <<~'RUBY',
            render_message(<<~TEXT, I18n.t("notice.label"))
              #{I18n.t("notice")}
            TEXT
            render_overlap(<<~TEXT, I18n.t(
              #{I18n.t("overlap.inner")}
            TEXT
              "overlap.outer"))
            I18n.t("with_heredoc", default: <<~TEXT)
              #{I18n.t("heredoc.nested")}
            TEXT
          RUBY
        )
        File.write(
          File.join(dir, "compact_and_matchers.rb"),
          <<~RUBY,
            I18n.t'compact.key'
            I18n.t:symbol_key
            User.human_attribute_name(:email)
          RUBY
        )
        File.write(
          File.join(helpers_dir, "sample_helper.rb"),
          <<~RUBY,
            module SampleHelper
              def greet
                t(".hello")
              end
            end
          RUBY
        )
        File.write(
          File.join(helpers_dir, "nested_helper.rb"),
          <<~RUBY,
            module NestedHelper
              def greet
                I18n.t("nested.outer", default: t(".fallback"))
              end
            end
          RUBY
        )

        config = { paths: [dir], relative_roots: [helpers_dir] }
        custom_scanner = I18nSpecScanners::RubyAstScanner.new(config: config)
        default_scanner = I18n::Tasks::Scanners::RubyAstScanner.new(config: config)
        expect(key_snapshots(custom_scanner)).to eq(key_snapshots(default_scanner))

        # Also verify tree-insertion parity (sibling insertion order affects parent/child subtrees).
        custom_tree = I18n::Tasks::Data::Tree::Siblings.from_key_occurrences(custom_scanner.keys).to_hash
        default_tree = I18n::Tasks::Data::Tree::Siblings.from_key_occurrences(default_scanner.keys).to_hash
        expect(custom_tree).to eq(default_tree)
      end
    end

    it "matches default ERB scanner including i18n-tasks-use magic comments and compact symbol calls" do
      Dir.mktmpdir do |dir|
        File.write(
          File.join(dir, "magic_comment.html.erb"),
          <<~ERB,
            <%# i18n-tasks-use t("ui.label") %>
            <% render_widget %>
            <%= t("ui.label") %>
          ERB
        )
        File.write(
          File.join(dir, "ordinary.html.erb"),
          <<~ERB,
            <% non_translation_helper %>
            <%= I18n.t:erb_symbol_key %>
          ERB
        )

        config = { paths: [dir] }
        custom_scanner = I18nSpecScanners::ErbAstScanner.new(config: config)
        default_scanner = I18n::Tasks::Scanners::ErbAstScanner.new(config: config)
        expect(key_snapshots(custom_scanner)).to eq(key_snapshots(default_scanner))
      end
    end
  end

  # `ja` is left out of the i18n-tasks `locales` list until all of its locale
  # files exist (see config/i18n-tasks.yml), so check the file it ships here.
  context "with the partially translated ja locale" do
    it "translates every key in config/locales/en.yml" do
      missing_ja_keys = i18n.missing_keys(locales: ["ja"], types: [:diff]).leaves.filter_map do |node|
        node.full_key if node.data[:path] == "config/locales/ja.yml"
      end
      expect(missing_ja_keys).to be_empty, "Missing ja i18n keys: #{missing_ja_keys}"
    end

    it "does not have inconsistent interpolations" do
      ja_interpolations = i18n.inconsistent_interpolations(locales: ["ja"])
      expect(ja_interpolations).to be_empty,
                                   "Inconsistent ja interpolations: #{details(ja_interpolations)}"
    end
  end
end
