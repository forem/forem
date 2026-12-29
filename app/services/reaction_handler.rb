class ReactionHandler
  MAX_DEADLOCK_RETRIES = 2

  class Result
    attr_accessor :action, :category, :reaction

    delegate :errors_as_sentence, to: :reaction

    def initialize(reaction: nil, action: nil, category: nil)
      @reaction = reaction
      @category = category
      @action = action
    end

    def success?
      reaction.errors.none?
    end
  end

  def self.create(params, current_user:)
    new(params, current_user: current_user).create
  end

  def self.toggle(params, current_user:)
    new(params, current_user: current_user).toggle
  end

  def initialize(params, current_user:)
    @current_user = current_user

    @params = params
    @reactable_id = params[:reactable_id]
    @reactable_type = params[:reactable_type]
    @category = params[:category] || "like"
  end

  attr_reader :category, :params, :current_user, :reactable_type, :reactable_id

  delegate :rate_limiter, to: :current_user

  def create
    destroy_contradictory_mod_reactions if %w[Article Comment].include?(reactable_type)
    return noop_result if existing_reaction

    create_new_reaction
  end

  def toggle
    destroy_contradictory_mod_reactions if %w[Article Comment].include?(reactable_type)
    return handle_existing_reaction if existing_reaction

    create_new_reaction
  end

  private

  def destroy_contradictory_mod_reactions
    return unless ReactionCategory[category]&.privileged?

    reactions = Reaction.contradictory_mod_reactions(
      category: category,
      reactable_id: reactable_id,
      reactable_type: reactable_type,
      user: current_user,
    )
    return if reactions.blank?

    reactions.find_each { |reaction| destroy_reaction(reaction) }
  end

  def destroy_reaction(reaction)
    destroyed_reaction = Reaction.transaction do
      locked = Reaction.lock.find_by(id: reaction.id)
      next unless locked

      locked.destroy
      locked
    end

    return unless destroyed_reaction

    sink_articles(destroyed_reaction)
    send_notifications_without_delay(destroyed_reaction)
    destroyed_reaction
  end

  def existing_reaction
  @existing_reaction ||= Reaction.where(
    user_id: current_user.id,
    reactable_id: reactable_id,
    reactable_type: reactable_type,
    category: category,
  ).first
  end

  def create_new_reaction
    reaction = build_reaction(category)
    result = result(reaction, nil)

    begin
      if save_reaction(result)
        reaction = result.reaction
        rate_limit_reaction_creation
        sink_articles(reaction)
        send_notifications(reaction)
        record_feed_event(reaction)
        update_last_reacted_at(reaction)
      end
    rescue ActiveRecord::RecordNotUnique
      Rails.logger.error "Reaction already exists: #{result.reaction.inspect}"
    end

    result.action = "create"

    if category == "readinglist" && current_user.setting.experience_level
      rate_article(result.reaction)
    end

    if current_user.auditable?
      Audit::Logger.log(:moderator, current_user, params.dup)
    end

    result
  end

  def save_reaction(result)
    attempts = 0
    begin
      result.reaction = build_reaction(category) if attempts.positive?
      result.reaction.save
    rescue ActiveRecord::Deadlocked
      attempts += 1
      raise if attempts > MAX_DEADLOCK_RETRIES

      sleep(0.05 * attempts)
      retry
    end
  end

  def build_reaction(category)
    create_params = {
      user: current_user,
      reactable_id: reactable_id,
      reactable_type: reactable_type,
      category: category
    }
    if category && ReactionCategory[category]&.negative? &&
        (current_user&.any_admin? || current_user&.super_moderator?)
      create_params[:status] = "confirmed"
    end
    Reaction.new(create_params)
  end

  def handle_existing_reaction
    locked_reaction = destroy_reaction(existing_reaction)
    log_audit(locked_reaction) if locked_reaction
    result(existing_reaction, "destroy")
  end

  def log_audit(reaction)
    return unless reaction.negative? && current_user.auditable?

    updated_params = params.dup
    updated_params[:action] = "destroy"
    Audit::Logger.log(:moderator, current_user, updated_params)
  end

  def result(reaction, action)
    Result.new category: category, reaction: reaction, action: action
  end

  def rate_limit_reaction_creation
    rate_limiter.track_limit_by_action(:reaction_creation)
  end

  def sink_articles(reaction)
    Moderator::SinkArticles.call(reaction.reactable_id) if vomit_on_user?
  end

  def send_notifications(reaction)
    return if reaction.skip_notification_for?(nil)

    Notification.send_reaction_notification(reaction, reaction.target_user)
    return unless reaction.reaction_on_organization_article?

    Notification.send_reaction_notification(reaction, reaction.reactable.organization)
  end

  def send_notifications_without_delay(reaction)
    return if reaction.skip_notification_for?(nil)

    Notification.send_reaction_notification_without_delay(reaction, reaction.target_user)
    return unless reaction.reaction_on_organization_article?

    Notification.send_reaction_notification_without_delay(reaction, reaction.reactable.organization)
  end

  def record_feed_event(reaction)
    return unless (reaction.visible_to_public? || reaction.category == "readinglist") &&
      reaction.reactable_type == "Article"

    FeedEvent.record_journey_for(reaction.user, article: reaction.reactable, category: :reaction)
  end

  def rate_article(reaction)
    user_experience_level = current_user.setting.experience_level
    return unless user_experience_level

    RatingVote.create(article_id: reaction.reactable_id,
                      group: "experience_level",
                      user_id: current_user.id,
                      context: "readinglist_reaction",
                      rating: user_experience_level)
  end

  def noop_result
    Result.new category: category, action: "none", reaction: existing_reaction
  end

  def vomit_on_user?
    reactable_type == "User" && category == "vomit"
  end

  def update_last_reacted_at(reaction)
    reaction.user.touch(:last_reacted_at)
  end
end
