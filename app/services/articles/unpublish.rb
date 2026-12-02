module Articles
  module Unpublish
    FRONT_MATTER = /\A\s*---\s*\n.*?\n---/m
    FRONT_MATTER_PUBLISHED = /^([ \t]*)["']?published["']?\s*:.*$/

    module_function

    def call(user, article)
      attributes = { published: false }
      if article.has_frontmatter?
        attributes[:body_markdown] = article.body_markdown.sub(FRONT_MATTER) do |front_matter|
          front_matter.gsub(FRONT_MATTER_PUBLISHED, '\1published: false')
        end
      end

      Articles::Updater.call(user, article, attributes)
    end
  end
end
