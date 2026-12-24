require "fileutils"
require "i18n/tasks"
require "prism"
require "tmpdir"

# Speeds up the read-only i18n-tasks audit by pre-filtering files and ERB tags
# without translation calls, parsing Ruby files via masked Prism slices instead
# of running whitequark/parser over entire unrelated files (falling back to the
# full-file scan whenever receiverless calls, heredocs, overlapping ranges, or
# non-monotonic AST visitation order could change resolution or ordering), and
# parsing ERB tags directly via Prism with indexed locale diff checks.
module I18nSpecScanners
  CALL_NAMES = %i[t t! translate translate!].freeze
  AST_MATCHER_HINT = /\b(?:default_i18n_subject|human_attribute_name|model_name\s*\.\s*human)\b/
  ERB_CODE_CHARS = ["=", nil, "-"].freeze
  SCALAR_ARRAY_NODES = [
    Prism::StringNode, Prism::SymbolNode, Prism::IntegerNode, Prism::TrueNode, Prism::FalseNode
  ].freeze
  SPECIAL_KEY_RE = /\A\z|[.{}()\[\]<>]/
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
    def keys
      traverse_files { |path| scan_file(path) }.flatten(1).group_by(&:first).map do |key, pairs|
        I18n::Tasks::Scanners::Results::KeyOccurrences.new(key: key, occurrences: pairs.map(&:second))
      end
    end

    protected

    def scan_file(path)
      return super if !config[:strict] || config[:receiver_messages] || config[:ast_matchers].present?

      source = read_file(path)
      return [] unless source.include?("<%") && TRANSLATION_HINT.match?(source)
      return super if source.include?("i18n-tasks-use") || AST_MATCHER_HINT.match?(source)

      @scan_lines = nil
      catch(:fallback) { scan_erb_with_prism(path, source) } || super
    end

    private

    def path_root(path, roots)
      ((@sorted_roots ||= {})[roots] ||= roots.map { |p| expand_path(p) }.sort.reverse)
        .detect { |root| path.start_with?(root) }
    end

    def scan_erb_with_prism(path, source)
      source = source.gsub("\r\n", "\n") if source.include?("\r\n")
      line_starts = nil
      results = []
      source.scan(DEFAULT_REGEXP) do |indicator, code, _tailch, _rspace|
        match = Regexp.last_match
        character = indicator&.[](0)
        next unless ERB_CODE_CHARS.include?(character) && TRANSLATION_HINT.match?(code)

        parsed = Prism.parse(code.sub(I18n::Tasks::Scanners::LocalRubyParser::BLOCK_EXPR, ""))
        throw(:fallback) if parsed.failure?

        line_starts ||= source.enum_for(:scan, "\n").each_with_object([0]) { |_, s| s << Regexp.last_match.end(0) }
        @scan = [path, source, line_starts, match.begin(0) + 2 + (character&.size || 0), results]
        walk_prism_node(parsed.value)
      end
      results.compact
    rescue StandardError => e
      raise I18n::Tasks::CommandError.new(e, "Error scanning #{path}: #{e.message}")
    ensure
      @method_name = nil
    end

    def walk_prism_node(node)
      if node.is_a?(Prism::DefNode) && node.receiver.nil?
        @method_name = node.name
        node.compact_child_nodes.each { |child| walk_prism_node(child) }
        return @method_name = nil
      end

      @scan.last << build_prism_occurrence(node) if matching_call?(node)
      unless_else = node.is_a?(Prism::UnlessNode) && node.else_clause
      children = unless_else ? [node.predicate, unless_else, node.statements].compact : node.compact_child_nodes
      children.each { |child| walk_prism_node(child) }
    end

    def matching_call?(node)
      node.is_a?(Prism::CallNode) && !node.safe_navigation? && CALL_NAMES.include?(node.name) &&
        (node.receiver.nil? || (node.receiver.is_a?(Prism::ConstantReadNode) && node.receiver.name == :I18n))
    end

    def build_prism_occurrence(node)
      key, default_arg = extract_call_key_and_default(node)
      return unless key

      path, source, line_starts, offset_base = @scan
      full_key = node.receiver.nil? ? absolute_key(key, path, calling_method: @method_name) : key
      pos = offset_base + node.location.start_character_offset
      line_idx = (line_starts.bsearch_index { |idx| idx > pos } || line_starts.length) - 1
      @scan_lines ||= source.split("\n", -1)
      [full_key, I18n::Tasks::Scanners::Results::Occurrence.new(
        path: path, pos: pos, line_num: line_idx + 1, line_pos: pos - line_starts[line_idx],
        line: @scan_lines[line_idx], raw_key: key, default_arg: default_arg
      )]
    end

    def extract_call_key_and_default(node)
      args = node.arguments&.arguments
      return unless (key = args && extract_prism_string(args[0]))

      options = args[1]
      return [key, nil] unless options.is_a?(Prism::KeywordHashNode) || options.is_a?(Prism::HashNode)

      if (scope_assoc = find_hash_assoc(options, "scope"))
        return if (scope = extract_prism_string(scope_assoc.value, array_join: true)).nil?

        key = "#{scope}.#{key}" unless scope.empty?
      end
      default_assoc = find_hash_assoc(options, "default")
      throw(:fallback) if default_assoc&.value.is_a?(Prism::HashNode)
      [key, default_assoc && extract_prism_string(default_assoc.value)]
    end

    def find_hash_assoc(hash_node, name)
      hash_node.elements.detect do |el|
        el.is_a?(Prism::AssocNode) &&
          (el.key.is_a?(Prism::SymbolNode) || el.key.is_a?(Prism::StringNode)) && el.key.unescaped == name
      end
    end

    def extract_prism_string(node, array_join: false)
      case node
      when Prism::StringNode, Prism::SymbolNode
        node.unescaped if node.location.start_line == node.location.end_line
      when Prism::IntegerNode then node.value.to_s
      when Prism::TrueNode, Prism::FalseNode, Prism::NilNode then node.is_a?(Prism::NilNode) ? "" : node.slice
      when Prism::ArrayNode
        return unless array_join

        parts = node.elements.map { |el| extract_prism_string(el) if SCALAR_ARRAY_NODES.include?(el.class) }
        parts.compact.reject(&:empty?).join(".") if parts.none?(&:nil?)
      end
    end
  end

  class SequentialMultiplexer < I18n::Tasks::Scanners::ScannerMultiplexer
    private

    def collect_results
      @scanners.map(&:keys)
    end
  end

  class Task < I18n::Tasks::BaseTask
    # missing_used_forest iterates every locale and calls used_tree(strict: true)
    # repeatedly without caching; memoize the immutable tree per argument tuple.
    def used_tree(key_filter: nil, strict: nil, include_raw_references: false)
      key = [key_filter, strict?(strict), include_raw_references]
      no_refs = locales.none? { |loc| locale_index(loc)[:has_references] }
      (@used_tree_cache ||= {})[key] ||= no_refs ? used_in_source_tree(key_filter: key_filter, strict: strict) : super
    end

    def missing_used_tree(locale)
      idx = locale_index(locale)
      return super if data.config[:external].present? || idx[:has_special_keys]

      ign = ignore_pattern(:missing)
      used_tree(strict: true).leaves.any? { |n| missing_key?(idx, ign, n.full_key(root: false)) } ? super : empty_forest
    end

    def missing_diff_tree(locale, compared_to = base_locale)
      target = locale_index(locale)
      src = locale_index(compared_to)
      base_idx = compared_to.to_s == base_locale.to_s ? src : locale_index(base_locale)
      return super if data.config[:external].present? || [target, src, base_idx].any? { |i| i[:has_special_keys] }

      ign = ignore_pattern(:missing)
      src[:leaves].any? { |k, _| missing_key?(target, ign, depluralized(k, src, base_idx)) } ? super : empty_forest
    end

    def inconsistent_interpolations(locales: nil, base_locale: nil)
      base = base_locale || self.base_locale
      base_idx = locale_index(base)
      others = ((locales || self.locales) - [base]).map { |loc| locale_index(loc) }
      return super if base_idx[:has_special_keys] || others.any? { |i| i[:has_special_keys] }

      ign = ignore_pattern(:inconsistent_interpolations)
      base_idx[:leaves].any? { |k, n| interpolation_mismatch?(k, n.value, others, ign) } ? super : empty_forest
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

        SequentialMultiplexer.new(scanners: scanners)
      end
    end

    private

    def depluralized(key, src, base_idx)
      return key unless key.match?(I18n::Tasks::PluralKeys::PLURAL_KEY_RE)

      parent = key.rpartition(".").first
      return src[:plural_parents].include?(parent) ? parent : key if src[:present][parent]&.children?

      !src.equal?(base_idx) && base_idx[:plural_parents].include?(parent) ? parent : key
    end

    def missing_key?(idx, ignored, key)
      !idx[:present].key?(key) && !ignored&.match?(key)
    end

    def interpolation_mismatch?(key, value, others, ignored)
      return false if !value.is_a?(String) || ignored&.match?(key)

      var_re = I18n::Tasks::Interpolations.variable_regex
      base_has_var = value.include?("%{")
      base_vars = nil
      others.any? do |other|
        other_val = other[:present][key]&.value
        next false if !other_val.is_a?(String) || (!base_has_var && other_val.index("%{").nil?)

        base_vars ||= Set.new(value.scan(var_re))
        base_vars != Set.new(other_val.scan(var_re))
      end
    end

    def locale_index(locale)
      (@locale_index ||= {})[locale.to_s] ||= begin
        loc_key = locale.to_s
        forest = data[locale]
        index = { present: {}, leaves: [], plural_parents: Set.new, has_references: false, has_special_keys: false }
        index[:has_special_keys] = true if forest.first&.key != loc_key
        forest.each do |root|
          if root.leaf?
            index[:has_references] ||= root.reference?
            index[:has_special_keys] = true
          elsif root.children?
            index_node_children(root, nil, index, primary: root.key == loc_key)
          end
        end
        index
      end
    end

    def index_node_children(parent, prefix, index, primary:)
      parent.children.each do |node|
        index[:has_special_keys] = true if SPECIAL_KEY_RE.match?(node.key)
        full_key = prefix ? "#{prefix}.#{node.key}" : node.key
        if node.leaf?
          index[:leaves] << [full_key, node]
          index[:present][full_key] = node if primary && !node.value.nil?
          index[:has_references] = true if node.reference?
        else
          index[:present][full_key] = node if primary
          index[:plural_parents] << full_key if primary && plural_forms?(node.children)
          index_node_children(node, full_key, index, primary: primary) if node.children?
        end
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

  it "tracks individual favorites keys despite the grouped translation lookup" do
    favorites_keys = i18n.data[i18n.base_locale].key_names.grep(/\Afavorites\./)
    expect(favorites_keys - i18n.used_tree(strict: true).key_names).to be_empty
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
        views_dir = File.join(dir, "app", "views")
        FileUtils.mkdir_p(views_dir)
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
        card_erb = "<p>café</p>\r\n<%= link_to t(\".title\") do %>\r\n" \
                   "<%= t(\"heading\", scope: [:cards, \"\", :top], default: \"Défault\") %>\r\n" \
                   "<%=\r\n  t(\".multiline\")\r\n%><%= t(\"dyn.\#{kind}\") %><%= t(\".ml\", default: \"a\nb\") %>\r\n"
        File.binwrite(File.join(views_dir, "_card.html.erb"), card_erb)
        File.write(File.join(dir, "conditional.html.erb"), "<% if ready && x != I18n.t(\"fb.cond\") %><% end %>\n")

        [{ strict: true }, { strict: false },
         { strict: true, receiver_messages: [] }, { strict: true, receiver_messages: {} }].each do |opts|
          config = { paths: [dir], relative_roots: [views_dir], **opts }
          custom_scanner = I18nSpecScanners::ErbAstScanner.new(config: config)
          default_scanner = I18n::Tasks::Scanners::ErbAstScanner.new(config: config)
          allow(custom_scanner).to receive(:scan_erb_with_prism).and_call_original
          expect(key_snapshots(custom_scanner)).to eq(key_snapshots(default_scanner))
          expect(custom_scanner).to have_received(:scan_erb_with_prism).at_least(:once) if opts == { strict: true }
          expect(custom_scanner).not_to have_received(:scan_erb_with_prism) unless opts == { strict: true }
        end
      end
    end

    it "matches default Task on missing keys, interpolations, dotted keys, and secondary roots", :aggregate_failures do
      pct = "%"
      [
        ['<%= t("used.missing") %><%= t("shared.ok") %>',
         { "en" => { "shared" => { "ok" => "Hi #{pct}{name}", "only_en" => "Only" } } },
         { "fr" => { "shared" => { "ok" => "Salut #{pct}{nom}" } } },
         %w[en.used.missing fr.shared.only_en fr.used.missing], %w[fr.shared.ok]],
        ['<%= t("controllers.foo.title") %>', { "en" => { "controllers" => { "foo" => { "title" => "Hi" } } } },
         { "fr" => { "controllers.foo.title" => "Salut" } }, %w[fr.controllers.foo.title], []],
        ['<%= t("ok") %>', { "en" => { "ok" => "Hi", "items" => { "one" => "1", "other" => "2" } } },
         { "fr" => { "ok" => "Salut" }, "en" => { "stray" => "Oops", "items" => { "one" => "1" } } },
         %w[en.stray fr.items.one fr.items.other], []],
        ['<%= t("alias_k") %>', { "en" => { "ok" => "Hi", "x" => "A #{pct}{a}" }, "fr" => { "x" => "B #{pct}{b}" } },
         { "fr" => { "ok" => "Salut", "x" => "A #{pct}{a}" }, "en" => { "alias_k" => :ok } },
         %w[en.alias_k fr.alias_k], %w[fr.x], %w[alias_k ok]],
      ].each do |erb, en_hash, fr_hash, expected_missing, expected_interp, expected_used|
        Dir.mktmpdir do |dir|
          { "app.html.erb" => erb, "en.yml" => en_hash.to_yaml, "fr.yml" => fr_hash.to_yaml }
            .each { |name, content| File.write(File.join(dir, name), content) }
          cfg = { base_locale: "en", locales: %w[en fr],
                  data: { read: [File.join(dir, "#{pct}{locale}.yml")] }, search: { paths: [dir] } }
          custom = I18nSpecScanners::Task.new(**cfg)
          default = I18n::Tasks::BaseTask.new(**cfg)
          expect(custom.missing_used_tree("fr").key_names(root: true))
            .to eq(default.missing_used_tree("fr").key_names(root: true))
          expect(custom.missing_keys.key_names(root: true))
            .to eq(default.missing_keys.key_names(root: true)).and match_array(expected_missing)
          expect(custom.inconsistent_interpolations.key_names(root: true))
            .to eq(default.inconsistent_interpolations.key_names(root: true)).and eq(expected_interp)
          next unless expected_used

          expect(custom.used_tree(strict: true).key_names)
            .to eq(default.used_tree(strict: true).key_names).and match_array(expected_used)
        end
      end
    end
  end
end
