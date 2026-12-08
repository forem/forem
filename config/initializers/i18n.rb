# Rails' default backend only selects :zero, :one and :other for pluralized
# keys. config/locales/**/ar.yml uses the full set of Arabic CLDR categories
# (zero, one, two, few, many, other), so enable the Pluralization backend and
# register the Arabic rule. Only :ar defines a rule, so other locales keep the
# default behaviour. The rule is loaded from a .rb file on I18n.load_path
# (rather than stored in this initializer) so that it survives I18n.reload!
# in development.
I18n::Backend::Simple.include(I18n::Backend::Pluralization)
I18n.load_path << Rails.root.join("config", "i18n", "plural_rules", "ar.rb").to_s
