module FavoritesHelper
  # Emits the mount node for the Preact FavoriteControl with initial server-rendered markup.
  # The node also carries the translated copy for the control, including the
  # confirmation dialog shown before a gem is given.
  #
  # @param favoritable [Article, Comment] the content the gem is given to
  # @param variant [Symbol] where the control is rendered (+:article+, +:dropdown+ or +:comment+)
  # @return [ActiveSupport::SafeBuffer, nil] the mount node, or nil when the
  #   +community_favorites+ feature flag is disabled
  def favorite_control_tag(favoritable, variant: :article)
    return unless FeatureFlag.enabled?(:community_favorites)

    favoritable = favoritable.object if favoritable.try(:decorated?)

    favorited = favoritable.favorited_by_user_id.present?
    # A literal namespace hides individual keys from i18n-tasks. CommentsHelper covers all but these two.
    # i18n-tasks-use t("favorites.confirm.title_article")
    # i18n-tasks-use t("favorites.confirm.body_article")
    namespace = "favorites"
    translations = t(namespace, default: {})
    copy = ->(*keys) { translations.dig(*keys) || t("favorites.#{keys.join('.')}") }
    label = copy.call(favorited ? :favorited : :favorite)
    comment = favoritable.is_a?(Comment)

    inner_content = case variant.to_sym
                    when :article
                      if favorited
                        tag.span(
                          class: "favorite-reaction favorite-control favorite-control--favorited " \
                                 "crayons-tooltip__activator relative",
                          role: "img",
                          aria: { label: label },
                        ) do
                          concat tag.span(
                            crayons_icon_tag("favorite-filled", native: true),
                            class: "crayons-reaction__icon crayons-reaction__icon--borderless",
                          )
                          concat tag.span(label, data: { testid: "tooltip" }, class: "crayons-tooltip__content")
                        end
                      else
                        tag.button(
                          type: "button",
                          class: "favorite-reaction favorite-control crayons-tooltip__activator relative",
                          aria: { label: label },
                        ) do
                          concat tag.span(
                            crayons_icon_tag("favorite", native: true),
                            class: "crayons-reaction__icon crayons-reaction__icon--borderless",
                          )
                          concat tag.span(label, data: { testid: "tooltip" }, class: "crayons-tooltip__content")
                        end
                      end
                    when :dropdown
                      if favorited
                        tag.span(
                          class: "flex justify-between crayons-link crayons-link--block w-100 bg-transparent " \
                                 "border-0 favorite-control favorite-control--favorited",
                          role: "img",
                          aria: { label: label },
                        ) do
                          concat tag.span(label, class: "fw-bold")
                          concat crayons_icon_tag("small-favorite-filled", native: true, class: "mx-2 shrink-0")
                        end
                      else
                        tag.button(
                          type: "button",
                          class: "flex justify-between crayons-link crayons-link--block w-100 bg-transparent " \
                                 "border-0 favorite-control",
                          aria: { label: label },
                        ) do
                          concat tag.span(label, class: "fw-bold")
                          concat crayons_icon_tag("small-favorite", native: true, class: "mx-2 shrink-0")
                        end
                      end
                    when :comment
                      if favorited
                        tag.span(
                          class: "crayons-btn crayons-btn--ghost crayons-btn--s crayons-btn--icon " \
                                 "favorite-control favorite-control--favorited crayons-tooltip__activator relative",
                          role: "img",
                          aria: { label: label },
                        ) do
                          concat crayons_icon_tag("small-favorite-filled", native: true)
                          concat tag.span(label, data: { testid: "tooltip" }, class: "crayons-tooltip__content")
                        end
                      end
                    end

    tag.span(
      class: "favorite-control-root",
      data: {
        favorite_control: true,
        variant: variant,
        favoritable_type: favoritable.class.name,
        favoritable_id: favoritable.id,
        favoritable_user_id: favoritable.user_id,
        favorited: favorited,
        favorited_by_user_id: favoritable.favorited_by_user_id,
        label_favorite: copy.call(:favorite),
        label_favorited: copy.call(:favorited),
        label_favorited_by_you: copy.call(:favorited_by_you),
        confirm_title: copy.call(:confirm, comment ? :title_comment : :title_article),
        confirm_body: copy.call(:confirm, comment ? :body_comment : :body_article),
        confirm_submit: copy.call(:confirm, :submit),
        confirm_cancel: copy.call(:confirm, :cancel),
        modal_title: copy.call(:modal, :title),
        modal_body: copy.call(:modal, :body),
        modal_remaining_zero: copy.call(:modal, :remaining_zero),
        modal_remaining_one: copy.call(:modal, :remaining_one),
        modal_remaining_other: copy.call(:modal, :remaining_other),
        modal_remaining_unlimited: copy.call(:modal, :remaining_unlimited),
        modal_remaining_earned_zero: copy.call(:modal, :remaining_earned_zero),
        modal_remaining_earned_one: copy.call(:modal, :remaining_earned_one),
        modal_remaining_earned_other: copy.call(:modal, :remaining_earned_other),
        modal_close: copy.call(:modal, :close),
        modal_exhausted_title: copy.call(:modal_exhausted, :title),
        modal_exhausted_body: copy.call(:modal_exhausted, :body),
        modal_exhausted_body_earned: copy.call(:modal_exhausted, :body_earned),
        modal_exhausted_close: copy.call(:modal_exhausted, :close)
      },
    ) do
      inner_content
    end
  end
end
