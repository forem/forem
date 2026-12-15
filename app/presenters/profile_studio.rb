class ProfileStudio
  def initialize(draft)
    @draft = draft
    @user = draft.user
  end

  attr_reader :draft, :user

  def articles
    @articles ||= begin
      posts = draft.eligible_posts
      recent = posts.order(published_at: :desc, id: :desc).limit(30).select(:id)
      posts.where(id: recent).or(posts.where(id: pinned_ids + [draft.article_id].compact))
        .select(:id, :title, :path, :subforem_id, :description, :reading_time, :cached_tag_list, :published_at)
        .order(published_at: :desc, id: :desc).to_a
    end
  end

  def post_details
    articles.to_h do |post|
      [post.id, { path: post.url, description: post.description.to_s.truncate(180),
                  tags: post.cached_tag_list_array.first(4), minutes: post.reading_time }]
    end
  end

  def badges
    @badges ||= user.badges.distinct.select(:id, :title, :badge_image, :description).order(:title).to_a
  end

  def plain_text(value)
    CGI.unescapeHTML(ActionView::Base.full_sanitizer.sanitize(value.to_s).to_s).strip
  end

  def about
    @about ||= begin
      profile = user.profile&.decorate
      fields = %i[header left_sidebar].flat_map { |area| profile&.ui_attributes_for(area: area).to_a }
      fields.filter_map do |label, value|
        text = plain_text(value)
        [label, text.truncate(240)] if text.present?
      end
    end
  end

  def projects
    @projects ||= user.github_repos.featured.order(priority: :desc, id: :desc).limit(3)
      .select(:name, :url, :description, :language).map do |repo|
      { name: repo.name, url: repo.url, description: repo.description.to_s.truncate(140), language: repo.language }
    end
  end

  def starter
    featured = articles.detect { |post| pinned_ids.include?(post.id) } || articles.first
    sections = %w[lid first]
    sections.unshift("article") if featured
    sections.unshift("projects") if projects.any?
    sections << "writing" if articles.size > 1
    sections << "about" if about.any?
    {
      theme: starter_theme, cover: ProfileDraft::COVERS[user.id % ProfileDraft::COVERS.size],
      intro: user.profile&.summary.to_s.truncate(200), invitation: "",
      milestone: joined_milestone,
      story: I18n.l(user.created_at.to_date, format: I18n.t("views.profile_draft.joined_date")),
      article_id: featured&.id,
      sections: sections, stickers: starter_stickers
    }
  end

  private

  def joined_milestone
    I18n.t("views.profile_draft.joined", community: Settings::Community.community_name)
      .truncate(ProfileDraft::MAX_MILESTONE_LENGTH)
  end

  def pinned_ids
    @pinned_ids ||= user.profile_pins.where(pinnable_type: "Article").pluck(:pinnable_id)
  end

  def starter_theme
    return "terminal" if projects.any?
    return "journal" if articles.size >= 3

    "scrapbook"
  end

  def starter_stickers
    earned = badges.first(3).map { |badge| "badge-#{badge.id}" }
    art = ProfileDraft::STARTER_STICKERS.rotate(user.id)
    (earned + art).first(ProfileDraft::MAX_STICKERS)
  end
end
