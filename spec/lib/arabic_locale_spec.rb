require "rails_helper"

RSpec.describe "Arabic (ar) locale" do
  describe "plural rule" do
    let(:rule) { I18n.t(:"i18n.plural.rule", locale: :ar, resolve: false) }

    it "maps counts to the CLDR Arabic categories" do
      expected = {
        0 => :zero, 1 => :one, 2 => :two, 3 => :few, 10 => :few,
        11 => :many, 99 => :many, 100 => :other, 101 => :other, 102 => :other
      }
      expected.each do |count, category|
        expect(rule.call(count)).to eq(category), "expected #{count} to be #{category}"
      end
    end

    it "selects the two, few and many forms of a pluralized key" do
      expect(I18n.t("core.counted_user", count: 2, locale: :ar))
        .to eq(I18n.t("core.counted_user.two", locale: :ar))
      expect(I18n.t("core.counted_user", count: 3, locale: :ar))
        .to eq(I18n.t("core.counted_user.few", count: 3, locale: :ar))
      expect(I18n.t("core.counted_user", count: 11, locale: :ar))
        .to eq(I18n.t("core.counted_user.many", count: 11, locale: :ar))
    end

    it "leaves English pluralization unchanged" do
      expect(I18n.t("core.counted_user", count: 2, locale: :en))
        .to eq(I18n.t("core.counted_user.other", count: 2, locale: :en))
    end
  end

  describe "date and time names" do
    it "formats month names in Arabic rather than falling back to English" do
      formatted = I18n.l(Time.utc(2026, 12, 5, 10, 30), format: :comment, locale: :ar)
      expect(formatted).to include("ديسمبر")
      expect(formatted).not_to include("December")
    end

    it "uses Arabic abbreviated month names for short dates" do
      formatted = I18n.l(Time.utc(2026, 12, 5, 10, 30), format: :short, locale: :ar)
      expect(formatted).to include("ديسمبر")
    end
  end
end
