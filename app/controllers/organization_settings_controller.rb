class OrganizationSettingsController < ApplicationController
  include ImageUploads
  include OrganizationAdminScoped
  before_action :set_no_cache_header, only: %i[edit]

  before_action :check_org_verification_feature, only: [:request_verification]

  MEMBERS_PER_PAGE = 20

  def edit
    load_membership_data
    render partial: "member_list" if params[:mode] == "members" && request.xhr?
  end

  def request_verification
    verification_url = params[:verification_url].to_s.strip

    if verification_url.blank?
      flash[:verification_error] = I18n.t("views.organization_settings.verification.url_required")
      redirect_to organization_settings_path(@organization.slug, anchor: "section-verification")
      return
    end

    if @organization.url.blank?
      flash[:verification_error] = I18n.t("views.organization_settings.verification.website_required")
      redirect_to organization_settings_path(@organization.slug, anchor: "section-verification")
      return
    end

    normalized_verification_url = UrlDomainHelper.normalize_url(verification_url)
    unless same_domain?(normalized_verification_url, @organization.url)
      flash[:verification_error] = I18n.t("views.organization_settings.verification.domain_mismatch")
      redirect_to organization_settings_path(@organization.slug, anchor: "section-verification")
      return
    end

    @organization.update_columns(
      verification_url: normalized_verification_url,
      verification_status: Organization::VERIFICATION_STATUS_PENDING,
      verification_error: nil,
    )
    Organizations::VerifyLinkbackWorker.perform_async(@organization.id)

    flash[:verification_notice] = I18n.t("views.organization_settings.verification.check_started")
    redirect_to organization_settings_path(@organization.slug, anchor: "section-verification")
  end

  def preview
    renderer = ContentRenderer.new(params[:body_markdown].to_s, source: @organization, user: current_user)
    result = renderer.process
    render json: { processed_html: result.processed_html }
  rescue ContentRenderer::ContentParsingError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  def update
    unless valid_image?
      load_membership_data
      render :edit
      return
    end

    attributes = organization_params
    return head :bad_request unless attributes

    was_verified = @organization.verified?
    @organization.related_tag_names_limit = Organization::PRO_RELATED_TAG_NAMES_MAX
    if @organization.update(attributes.merge(profile_updated_at: Time.current))
      @organization.users.touch_all(:organization_info_updated_at)
      notice = I18n.t("organizations_controller.updated")
      if was_verified && !@organization.verified?
        notice += " #{I18n.t('views.organization_settings.verification.reset_on_domain_change')}"
      end
      flash[:settings_notice] = notice
      redirect_to organization_settings_path(@organization.slug)
    else
      load_membership_data
      render :edit
    end
  end

  private

  def load_membership_data
    @memberships = @organization.organization_memberships.includes(:user)
      .order(:id).page(page_number_param).per(MEMBERS_PER_PAGE)
  end

  def organization_params
    permitted = params.require(:organization).permit(
      :name, :summary, :tag_line, :slug, :url, :proof, :profile_image,
      :location, :company_size, :tech_stack, :email, :story,
      :bg_color_hex, :text_color_hex, :twitter_username, :github_username,
      :cta_button_text, :cta_button_url, :cta_body_markdown,
      :cover_image, :remove_cover_image, :directory_intro, :related_tag_names, :related_tag_names_shown,
      directory_categories: [],
      social_links: Organization::SOCIAL_LINK_PLATFORMS,
      header_cta: [:text, :url, { links: %i[text url logo_url] }]
    )

    unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[@organization])
      permitted.delete(:directory_intro)
      permitted.delete(:directory_categories)
      permitted.delete(:cover_image)
      permitted.delete(:remove_cover_image)
      permitted.delete(:related_tag_names)
      permitted.delete(:related_tag_names_shown)
    end

    result = related_tag_params(permitted.to_h)
    return unless result

    result.transform_values! do |value|
      value.instance_of?(String) ? ActionController::Base.helpers.strip_tags(value) : value
    end

    if result["social_links"].present?
      result["social_links"] = clean_link_fields(result["social_links"]).compact_blank
    end
    result["header_cta"] = clean_header_cta(result["header_cta"]) if result["header_cta"].present?
    result
  end

  # The form also sends the tags it showed. When the field is untouched, the tags are left alone,
  # so a profile save from a page opened before a site admin changed them doesn't undo that change.
  def related_tag_params(result)
    shown = result.delete("related_tag_names_shown")
    return result unless result.key?("related_tag_names")

    value = result["related_tag_names"]
    names = value.nil? ? [] : Organization.parse_related_tag_names(value)
    return unless names

    previous = Organization.parse_related_tag_names(shown) unless shown.nil?
    return if !shown.nil? && previous.nil?

    if names == previous
      result.delete("related_tag_names")
    else
      result["related_tag_names"] = names
    end
    result
  end

  def clean_link_fields(fields)
    fields.transform_values { |value| ActionController::Base.helpers.strip_tags(value.to_s).strip }
  end

  def clean_header_cta(cta)
    %w[text url].each do |key|
      cta[key] = ActionController::Base.helpers.strip_tags(cta[key].to_s).strip if cta[key]
    end
    if cta["links"].present?
      cta["links"] = cta["links"].filter_map do |link|
        clean_link_fields(link) if link["text"].present? && link["url"].present?
      end
      cta.delete("links") if cta["links"].empty?
    end

    # Clear the CTA entirely if the text is blank.
    cta["text"].present? ? cta : {}
  end

  def valid_image?
    valid_upload?(:profile_image) && valid_upload?(:cover_image)
  end

  def valid_upload?(field)
    image = params.dig("organization", field.to_s)
    return true unless image

    unless file?(image)
      @organization.errors.add(field, is_not_file_message)
      return false
    end

    if long_filename?(image)
      @organization.errors.add(field, filename_too_long_message)
      return false
    end

    true
  end

  def same_domain?(url1, url2)
    UrlDomainHelper.same_domain?(url1, url2)
  end

  def check_org_verification_feature
    not_found unless FeatureFlag.enabled?(:org_verification, FeatureFlag::Actor[@organization])
  end
end
