module Admin
  class SurveysController < Admin::ApplicationController
    layout "admin"
    helper_method :survey_access

    def index
      @surveys = survey_access.visible_surveys.order(created_at: :desc).page(params[:page]).per(25)
      survey_ids = @surveys.map(&:id)
      @polls_counts = survey_ids.any? ? Poll.where(survey_id: survey_ids).group(:survey_id).count : {}
    end

    def show
      @survey = survey_access.visible_surveys.includes(polls: :poll_options).find(params[:id])
      return redirect_to preview_admin_survey_path(@survey) unless survey_access.full_access?

      @start_date = parse_date_param(params[:start_date])&.beginning_of_day || @survey.created_at.beginning_of_day
      @end_date = parse_date_param(params[:end_date])&.end_of_day || Time.current.end_of_day
      date_range = @start_date..@end_date

      polls = @survey.polls
      poll_ids = polls.map(&:id)

      completions = @survey.survey_completions.where(completed_at: date_range)
        .group(:billboard_id).order(Arel.sql("COUNT(*) DESC, billboard_id"))
        .pluck(:billboard_id, Arel.sql("COUNT(*)"), Arel.sql("MAX(completed_at)"))
      @completions_by_billboard = completions.to_h { |id, count, _| [id, count] }
      completions_count = @completions_by_billboard.values.sum
      last_completed_at = completions.map(&:last).max
      poll_skips_counts, poll_text_response_counts, poll_vote_counts = load_poll_counts(poll_ids, date_range)

      @survey_stats = {
        polls_count: polls.size,
        completions_count: completions_count,
        # A unique index permits only one completion per user and survey.
        unique_respondents_count: completions_count,
        poll_votes_count: poll_vote_counts.values.sum,
        poll_skips_count: poll_skips_counts.values.sum,
        poll_text_responses_count: poll_text_response_counts.values.sum,
        last_completed_at: last_completed_at&.in_time_zone
      }

      @poll_data = build_poll_data(polls, date_range, poll_skips_counts, poll_text_response_counts, poll_vote_counts)
    end

    def new
      return head :forbidden unless survey_access.create?

      @survey = Survey.new(draft: FeatureFlag.enabled?(:survey_drafts))
      @survey.active = false if @survey.draft?
      @survey.polls.build
    end

    def edit
      @survey = survey_access.visible_surveys.includes(polls: :poll_options).find(params[:id])
    end

    def preview
      @survey = survey_access.visible_surveys.where(draft: true).includes(polls: :poll_options).find(params[:id])
      no_store
      response.headers["Surrogate-Control"] = "no-store"
    end

    def create
      draft_enabled = FeatureFlag.enabled?(:survey_drafts)
      submitted_params = survey_params
      attributes = submitted_params.merge(draft: draft_enabled)
      @survey = Survey.new
      return head :forbidden unless survey_access.save?(@survey, attributes)

      if params[:editing_draft] == "1" && !draft_enabled
        no_store
        return render :conflict, locals: { edits: submitted_params.to_h }, status: :conflict
      end

      @survey.assign_attributes(survey_access.create_attributes(attributes))

      if @survey.save
        log_survey_write("survey_create")
        flash[:success] = I18n.t("admin.surveys_controller.created")
        redirect_to admin_surveys_path
      else
        flash.now[:danger] = @survey.errors_as_sentence
        render :new
      end
    end

    def update
      @survey = survey_access.visible_surveys.find(params[:id])
      attributes = survey_params
      saved = @survey.with_lock do
        next :forbidden unless survey_access.save?(@survey, attributes)

        next :conflict if params[:editing_draft] == "1" && !@survey.draft?

        @survey.update(attributes)
      end
      return head :forbidden if saved == :forbidden

      if saved == :conflict
        no_store
        return render :conflict, locals: { edits: attributes.to_h }, status: :conflict
      end

      if saved
        log_survey_write("survey_update")
        flash[:success] = I18n.t("admin.surveys_controller.updated")
        redirect_to admin_surveys_path
      else
        flash.now[:danger] = @survey.errors_as_sentence
        render :edit
      end
    end

    def destroy
      return head :forbidden unless survey_access.full_access?

      @survey = Survey.find(params[:id])

      if @survey.with_lock { @survey.destroy }
        log_survey_write("survey_destroy")
        flash[:success] = I18n.t("admin.surveys_controller.deleted")
      else
        flash[:danger] = @survey.errors_as_sentence
      end
      redirect_to admin_surveys_path
    end

    private

    def survey_access
      @survey_access ||= SurveyPolicy.new(current_user, Survey)
    end

    def log_survey_write(action)
      Audit::Logger.log(:internal, current_user, { "action" => action, "survey_id" => @survey.id })
    end

    def parse_date_param(value)
      Time.zone.parse(value) if value.present?
    rescue ArgumentError, TypeError
      nil
    end

    def load_poll_counts(poll_ids, date_range)
      return [{}, {}, {}] if poll_ids.empty?

      [
        PollSkip.where(poll_id: poll_ids, created_at: date_range).group(:poll_id).count,
        PollTextResponse.where(poll_id: poll_ids, created_at: date_range).group(:poll_id).count,
        PollVote.where(poll_id: poll_ids, created_at: date_range).group(:poll_id, :poll_option_id).count,
      ]
    end

    def build_poll_data(polls, date_range, poll_skips_counts, poll_text_response_counts, poll_vote_counts)
      poll_votes_by_poll = poll_vote_counts.each_with_object(Hash.new(0)) do |((poll_id, _), count), totals|
        totals[poll_id] += count
      end

      polls.map do |poll|
        data = { poll: poll, skips: poll_skips_counts[poll.id] || 0 }

        if poll.text_input?
          total_responses = poll_text_response_counts[poll.id] || 0
          data[:total_responses] = total_responses
          data[:text_responses] = if total_responses.positive?
                                    poll.poll_text_responses.where(created_at: date_range)
                                      .order(created_at: :desc).limit(100)
                                      .pluck(:text_content, :created_at)
                                  else
                                    []
                                  end
        else
          data[:total_responses] = poll_votes_by_poll[poll.id]
          data[:options] = poll.poll_options.map do |opt|
            { id: opt.id, markdown: opt.markdown, votes: poll_vote_counts[[poll.id, opt.id]] || 0 }
          end
        end

        data
      end
    end

    def survey_params
      permitted = params.require(:survey).permit(
        :title, :type_of, :active, :display_title, :allow_resubmission,
        :daily_email_distributions, :extra_email_context_paragraph,
        :target_response_count, :target_completion_date,
        polls_attributes: [
          :id, :prompt_markdown, :type_of, :position, :scale_min, :scale_max, :_destroy,
          { poll_options_attributes: %i[id markdown supplementary_text position _destroy] }
        ]
      )
      if permitted.key?(:target_response_count) && permitted[:target_response_count].blank?
        permitted[:target_response_count] = 0
      end
      permitted
    end
  end
end
