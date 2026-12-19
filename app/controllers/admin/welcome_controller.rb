module Admin
  class WelcomeController < Admin::ApplicationController
    layout "admin"

    def index
      staff = User.staff_account
      threads = staff ? Article.where(user_id: staff.id) : Article.none
      @daily_threads = threads.where("title LIKE 'Welcome Thread - %'")
        .select(:id, :title, :path)
        .order(created_at: :desc, id: :desc)
        .page(page_number_param).per(25).without_count
    end

    def create
      welcome_thread = Article.create(
        body_markdown: welcome_thread_content,
        user: User.staff_account,
      )
      redirect_to "#{Addressable::URI.parse(welcome_thread.path).path}/edit"
    end

    private

    def welcome_thread_content
      I18n.t("admin.welcome_controller.thread_content",
             community: ::Settings::Community.community_name)
    end
  end
end
