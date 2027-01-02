require "rails_helper"

describe "Dependency Upgrades Verification" do
  describe "JsRoutes" do
    it "is loaded and generates routes JavaScript" do
      expect(defined?(JsRoutes)).to eq("constant")
      routes_js = JsRoutes.generate
      expect(routes_js).to include("JsRoutes")
      expect(routes_js).to include("rootPath")
    end
  end

  describe "Jbuilder" do
    it "renders templates successfully" do
      expect(defined?(Jbuilder)).to eq("constant")
      result = Jbuilder.new do |json|
        json.test_key "test_value"
      end.attributes!
      expect(result).to eq({ "test_key" => "test_value" })
    end
  end

  describe "PgSearch" do
    it "is loaded and configured" do
      expect(defined?(PgSearch)).to eq("constant")
      expect(PgSearch.respond_to?(:multisearch)).to be true
    end
  end

  describe "PgHero" do
    it "is loaded and analyzes queries with PgQuery" do
      expect(defined?(PgHero)).to eq("constant")
      expect(defined?(PgQuery)).to eq("constant")
      expect(Gem::Version.new(PgQuery::VERSION)).to be >= Gem::Version.new("18.1.0")

      normalized = PgQuery.normalize("SELECT id FROM users WHERE email = 'user@example.com'")
      expect(normalized).to eq("SELECT id FROM users WHERE email = $1")

      database = PgHero::Database.new(:primary, {})
      structure = database.__send__(
        :best_index_structure,
        "SELECT id FROM users WHERE email = 'user@example.com' AND created_at > '2025-01-01' ORDER BY id DESC",
      )
      expect(structure).to eq(
        table: "users",
        where: [
          { column: "email", op: "=" },
          { column: "created_at", op: ">" },
        ],
        sort: [{ column: "id", direction: "desc" }],
      )
    end
  end
end
