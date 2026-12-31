class ProfileDraftsController < ApplicationController
  before_action :set_no_cache_header
  before_action :authenticate_user!
  before_action :check_suspended
  before_action :require_profile_studio

  def edit
    @draft = ProfileDraft.find_or_initialize_by(user: current_user)
  end

  def update
    saved = current_user.with_lock do
      @draft = ProfileDraft.find_or_initialize_by(user: current_user)
      @conflict = params.key?(:revision) && params[:revision] != @draft.revision
      @draft.assign_attributes(draft_params)
      !@conflict && @draft.save
    end

    if saved
      redirect_to profile_draft_path, notice: I18n.t("views.profile_draft.saved"), status: :see_other
    elsif @conflict
      render :edit, status: :conflict
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private

  def require_profile_studio
    head :not_found unless FeatureFlag.enabled_for_user?(:profile_studio, current_user)
  end

  def draft_params
    permitted = params.require(:profile_draft).permit(
      :article_id, :theme, :cover, :intro, :invitation, :milestone, :story, stickers: [], sections: []
    )
    permitted[:stickers]&.compact_blank!
    permitted[:sections]&.compact_blank!
    permitted
  end
end
