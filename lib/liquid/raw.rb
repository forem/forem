# Patches Liquid::Raw to enforce a stricter `FullTokenPossiblyInvalid` regexp.
# Liquid 5.6+ moved `FullTokenPossiblyInvalid` onto `Liquid::BlockBody`, so
# `parse` must match against `Liquid::Raw::FullTokenPossiblyInvalid` directly.
# see https://github.com/Shopify/liquid/blob/master/lib/liquid/tags/raw.rb

module Liquid
  class Raw < Block
    remove_const(:FullTokenPossiblyInvalid) if defined?(FullTokenPossiblyInvalid)
    FullTokenPossiblyInvalid = /\A(.*)#{TagStart}\s*(\w+)\s*#{TagEnd}\z/om # rubocop:disable Naming/ConstantName

    def parse(tokens)
      @body = +""
      while (token = tokens.shift)
        if (match = FullTokenPossiblyInvalid.match(token)) && block_delimiter == match[2]
          parse_context.trim_whitespace = (token[-3] == WhitespaceControl)
          @body << match[1] unless match[1].empty?
          return
        end
        @body << token unless token.empty?
      end

      raise_tag_never_closed(block_name)
    end
  end

  Template.register_tag("raw", Raw)
end
