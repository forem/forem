module EmbedPageEditor
  extend ActiveSupport::Concern

  private

  def render_embed_editor(status: :ok)
    set_no_cache_header
    options = embed_editor_options
    @embed_pages = options.fetch(:owner).ordered_embed_pages.select(:id, :title, :slug).to_a
    render "embed_pages/editor", layout: "embed_editor", locals: options, status: status
  end

  def render_page_errors
    if !@page.embed_html?
      render @page.persisted? ? :edit : :new, status: :unprocessable_entity
    elsif request.format.json?
      render json: { errors: @page.errors.full_messages }, status: :unprocessable_entity
    else
      render_embed_editor(status: :unprocessable_entity)
    end
  end

  def render_saved_embed
    options = embed_editor_options
    render json: {
      title: @page.title,
      description: @page.description,
      slug_suffix: @page.slug.split("/").last,
      embed_url: URL.url("/#{@page.slug}"),
      edit_path: options.fetch(:edit_path).call(@page),
      update_path: options.fetch(:update_path)
    }
  end
end
