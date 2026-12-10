class GitPitchTag < LiquidTagBase
  PARTIAL = "liquids/gitpitch".freeze
  URL_REGEXP = %r{\A(http|https)://gitpitch\.com/[a-zA-Z0-9\-/]+\z}

  def initialize(_tag_name, link, _parse_context)
    super
    @link = parse_link(link)
  end

  def render(_context)
    ApplicationController.render(
      partial: PARTIAL,
      locals: {
        link: @link
      },
    )
  end

  private

  def parse_link(link)
    stripped_link = ActionController::Base.helpers.strip_tags(link)
    the_link = stripped_link.split.first
    raise_error unless valid_link?(the_link)
    the_link
  end

  def valid_link?(link)
    link_no_space = link.to_s.delete(" ")
    (link_no_space =~ URL_REGEXP)&.zero?
  end

  def raise_error
    raise StandardError, I18n.t("liquid_tags.git_pitch_tag.invalid_gitpitch_url")
  end
end

Liquid::Template.register_tag("gitpitch", GitPitchTag)
