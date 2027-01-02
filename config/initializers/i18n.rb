# Rails' default backend only selects :zero, :one and :other for pluralized
# keys. config/locales/**/ar.yml uses the full set of Arabic CLDR categories
# (zero, one, two, few, many, other), so enable the Pluralization backend and
# register the Arabic rule. Only :ar defines a rule, so other locales keep the
# default behaviour. The rule is loaded from a .rb file on I18n.load_path
# (rather than stored in this initializer) so that it survives I18n.reload!
# in development.
I18n::Backend::Simple.include(I18n::Backend::Pluralization)

# I18n::Backend::Pluralization#pluralizer looks the rule up without a default
# (I18n.t(:"i18n.plural.rule", locale: locale, resolve: false)). Only :ar ships
# a rule, and with config.i18n.raise_on_missing_translations = true Rails
# installs an exception handler that makes that lookup raise
# I18n::MissingTranslationData for every other locale. Fall back to nil
# instead, so pluralize() keeps the default zero/one/other behaviour.
module OptionalPluralRule
  protected

  def pluralizer(locale)
    pluralizers.fetch(locale) do
      pluralizers[locale] = I18n.t(:"i18n.plural.rule", locale: locale, resolve: false, default: nil)
    end
  end
end
I18n::Backend::Simple.include(OptionalPluralRule)

I18n.load_path << Rails.root.join("config", "i18n", "plural_rules", "ar.rb").to_s
