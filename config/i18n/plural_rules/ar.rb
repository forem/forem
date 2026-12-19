# CLDR cardinal plural rules for Arabic, integers only.
# https://www.unicode.org/cldr/charts/latest/supplemental/language_plural_rules.html
{
  ar: {
    i18n: {
      plural: {
        rule: lambda do |count|
          n = count.abs
          next :other unless n.finite? && n == n.to_i

          m = n.to_i % 100
          if n == 0
            :zero
          elsif n == 1
            :one
          elsif n == 2
            :two
          elsif (3..10).cover?(m)
            :few
          elsif (11..99).cover?(m)
            :many
          else
            :other
          end
        end
      }
    }
  }
}
