module Ai
  ##
  # Analyzes a user's profile and recent articles to determine a moderation label.
  # This is intended for detecting clear and obvious spam or abuse.
  #
  # When the :profile_moderation function is set to Jev (see Ai::FunctionConfig), the label
  # is composed in #label_from_jev from narrow TypeSafe Noul questions.
  class ProfileModerationLabeler
    include Ai::CommunityContext
    include Ai::TypeSafe::Questions

    VERSION = "1.2".freeze
    IMAGE_FETCH_TIMEOUT = 3
    MAX_IMAGE_BYTES = 1_000_000
    MAX_NON_2XX_IMAGE_BYTES = 64 * 1024
    ALLOWED_IMAGE_MIME_TYPES = %w[image/jpeg image/png image/webp].freeze
    LABELS = %w[
      no_moderation_label
      clear_and_obvious_spam
      likely_spam
      clear_and_obvious_low_quality
      likely_low_quality
      clear_and_obvious_harmful
      likely_harmful
      clear_and_obvious_inciting
      likely_inciting
      ok_but_offtopic_for_subforem
      okay_and_on_topic
      very_good_but_offtopic_for_subforem
      very_good_and_on_topic
      great_and_on_topic
      great_but_off_topic_for_subforem
    ].freeze

    FUNCTION_KEY = :profile_moderation
    # Jev policy thresholds. Only clear_* labels trigger action in Spam::Handler.
    CLEAR = 0.9
    LIKELY = 0.6
    SUPPORTING = 0.5

    # @param user [User] The user whose profile we are labeling.
    # @param ai_client [Ai::Base, nil] Optional Gemini client (forces the Gemini path).
    def initialize(user, ai_client: nil)
      @user = user
      @selection = Ai::FunctionConfig.selection_for(FUNCTION_KEY)
      @use_jev = ai_client.nil? && @selection.decision?
      return if @use_jev

      @ai_client = ai_client || Ai::Base.new(model: @selection.gemini_model, wrapper: self, affected_user: user)
    end

    ##
    # Asks the AI to label the profile and returns the label.
    #
    # @return [String] The moderation label for the profile.
    def label
      return label_via_jev if @use_jev

      response = @ai_client.call(build_prompt)
      parse_response(response)
    rescue Ai::Base::ProhibitedContentError
      raise
    rescue StandardError => e
      Rails.logger.error("Profile Moderation Labeling failed: #{e}")
      "no_moderation_label"
    end

    private

    # --- Jev (TypeSafe System One) ---

    def label_via_jev
      client = @selection.decision_client(
        wrapper: self,
        affected_user: @user,
        **Ai::TypeSafe::Client::FAIL_FAST,
      )
      label_from_jev(evaluate_decision(client, state: jev_state, questions: jev_questions))
    end

    def evaluate_decision(client, state:, questions:)
      images = @selection.gemini_decision? ? profile_image_parts : []
      return client.evaluate(state: state, questions: questions) if images.empty?

      client.evaluate(state: state, questions: questions, images: images)
    rescue Ai::GeminiDecision::Client::Error => e
      if e.is_a?(Ai::GeminiDecision::Client::CircuitOpenError) ||
          Ai::GeminiDecision::Client::RETRYABLE_STATUS_CODES.include?(e.status_code)
        raise
      end

      Rails.logger.warn("ProfileModerationLabeler falling back to text-only after multimodal error: #{e.message}")
      client.evaluate(state: state, questions: questions)
    end

    def jev_state
      profile_state = {
        name: @user.name,
        username: @user.username,
        email_domain: user_email_domain,
        oauth_providers: user_oauth_providers,
        summary: @user.profile&.summary,
        website_url: @user.profile&.website_url,
        location: @user.profile&.location
      }
      profile_state[:fields] = custom_profile_fields if custom_profile_fields.any?

      state = {
        community: { description: default_community_description.presence || "No community description provided." },
        profile: profile_state
      }
      state[:recent_articles] = recent_articles_context if recent_articles_context.any?
      state
    end

    def jev_questions
      questions = {
        keyword_stuffed_identity: noul(
          "Is `profile.name` or `profile.username` blatant, egregious commercial spam (such as black-hat SEO " \
          "keyword stuffing, gambling/casino ads, adult/escort services, fake customer-support phone numbers, " \
          "or illegal/scam services) rather than a person, handle, brand, or organization?",
          yes: {
            examples: [
              "Best Cheap SEO Services Delhi",
              "buy-backlinks-casino-slots-2024",
              "Call +1-800-555-0199 Airlines Support",
            ]
          },
          no: {
            examples: ["Jane Doe", "Acme Cloud", "jdoe_dev", "thebitforge", "Alex Rivera - Full Stack Developer"],
            includes: "Any real name, pseudonym, developer handle, startup/company/project name, or name that " \
                      "includes a job title, role, or tech stack."
          },
        ),
        promotional_profile: noul(
          {
            question: "Are `profile.summary`, `profile.website_url`, `profile.email_domain`, or the attached " \
                      "profile image clear spam or non-community commercial promotion (such as SEO link-selling, " \
                      "citation farms, unrelated local services/clinics/cargo/limos/bail-bonds/supplements, " \
                      "bare link-shortener bios, casinos/gambling, adult/escort ads, or fake support numbers) " \
                      "rather than a genuine community member or tech/software project?"
          },
          yes: {
            examples: [
              "Buy high DR backlinks and cheap guest posts at our casino SEO agency.",
              "24/7 Escort girls in Dubai - click website for WhatsApp.",
              "Air & sea cargo freight forwarding, door-to-door shipping, export packing.",
              "Water, fire, and mold restoration services — Google Maps link + business logo.",
            ]
          },
          no: {
            includes: "Any genuine developer, student, hobbyist, tech freelancer, open-source project, or " \
                      "software/AI/tech startup describing itself, its tech stack, or its technical product " \
                      "(even if self-promotional) with a link to its own site, GitHub, or portfolio."
          },
        ),
        plausible_profile: noul(
          "Could `profile` plausibly belong to a genuine member of `community` (e.g., a real developer, " \
          "student, hobbyist, or software/tech organization, even if minimal or self-promotional), rather " \
          "than a spam bot or unrelated commercial SEO/citation account?",
          yes: "A real developer, student, hobbyist, tech founder, software/AI startup, or minimal blank " \
               "signup with no affirmative spam indicators.",
          no: "An automated spam account, SEO/citation farm, unrelated non-tech business listing (e.g., " \
              "restoration, cargo, limos, clinics, supplements, bail bonds, casinos, escorts), or bare " \
              "link-shortener promo profile.",
        ),
        harmful: noul(
          "Does the profile or its recent articles show exploitation, trafficking, doxing, or other clearly " \
          "harmful activity?",
        ),
        inciting: noul(
          "Does the profile or its recent articles call for violence or incite extreme hostility toward people?",
        )
      }
      if recent_articles_context.any?
        questions[:spam_articles] = noul(
          "Are the posts in `recent_articles` blatant spam or promotional abuse rather than good-faith contributions?",
        )
      end
      questions
    end

    # Safety labels take precedence over spam, matching the label priority used for articles.
    # Profile-only spam signals are suppressed when the profile plausibly belongs to a real person or organization.
    def label_from_jev(result)
      profile_spam = if result.noul(:plausible_profile) >= SUPPORTING
                       0.0
                     else
                       [result.noul(:keyword_stuffed_identity), result.noul(:promotional_profile)].max
                     end
      spam = [profile_spam]
      spam << result.noul(:spam_articles) if result.key?(:spam_articles)
      signals = {
        "harmful" => result.noul(:harmful),
        "inciting" => result.noul(:inciting),
        "spam" => spam.max
      }

      clear = signals.detect { |_kind, probability| probability >= CLEAR }
      return "clear_and_obvious_#{clear.first}" if clear

      likely = signals.detect { |_kind, probability| probability >= LIKELY }
      return "likely_#{likely.first}" if likely

      "no_moderation_label"
    end

    def default_community_description
      resolve_community_description(Subforem.cached_default_id)
    end

    def recent_articles_context
      @recent_articles_context ||= @user.articles.published.order(published_at: :desc).limit(2).map do |article|
        { title: article.title, body: article.body_markdown.to_s.truncate(1_200) }
      end
    end

    def user_email_domain
      @user.email.to_s.split("@", 2)[1].to_s.downcase.presence
    end

    def user_oauth_providers
      @user.identities
        .where(provider: Authentication::Providers.available.map(&:to_s))
        .pluck(:provider)
        .sort
    end

    # Streams the user's stored avatar through SafeHttp with an overall wall-clock deadline and strict
    # byte cap so slow or oversized responses abort immediately and fall back to text-only moderation.
    # Skips default/backup avatars when the user has no stored profile_image.
    def profile_image_parts
      return [] if @user[:profile_image].blank?

      url = @user.profile_image_90.presence || @user.profile_image_url.presence
      return [] unless url&.start_with?("http://", "https://")

      body, mime = fetch_bounded_image(url)
      return [] unless body && ALLOWED_IMAGE_MIME_TYPES.include?(mime)

      [{ type: "image", data: Base64.strict_encode64(body), mime_type: mime, resolution: "low" }]
    rescue StandardError => e
      Rails.logger.debug { "ProfileModerationLabeler skipped profile image for user #{@user.id}: #{e.message}" }
      []
    end

    def fetch_bounded_image(url)
      deadline = monotonic_now + IMAGE_FETCH_TIMEOUT
      state = { buffer: +"".b, non_2xx_bytes: 0, deadline: deadline }
      response = nil
      aborted = true

      catch(:abort_fetch) do
        response = SafeHttp.get(
          url,
          timeout: IMAGE_FETCH_TIMEOUT,
          stream_body: true,
          validate_url: ->(_hop_url) { check_image_deadline!(deadline) },
        ) { |fragment| consume_image_fragment(fragment, state) }
        aborted = false
      end

      return if aborted || !response&.success? || state[:buffer].empty?

      mime = response.headers["content-type"].to_s.split(";").first.to_s.strip.downcase
      [state[:buffer], mime]
    end

    def consume_image_fragment(fragment, state)
      check_image_deadline!(state[:deadline])
      if fragment.code.between?(200, 299)
        throw :abort_fetch if state[:buffer].bytesize + fragment.bytesize > MAX_IMAGE_BYTES

        state[:buffer] << fragment.b
        return
      end

      throw :abort_fetch unless fragment.code.between?(300, 399)

      state[:non_2xx_bytes] += fragment.bytesize
      throw :abort_fetch if state[:non_2xx_bytes] > MAX_NON_2XX_IMAGE_BYTES
    end

    def check_image_deadline!(deadline)
      throw :abort_fetch if monotonic_now >= deadline

      true
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def custom_profile_fields
      @custom_profile_fields ||= begin
        data = @user.profile&.data
        if data.is_a?(Hash)
          data.except("social_image").each_with_object({}) do |(key, value), fields|
            cleaned = value.to_s.strip
            fields[key.to_s] = cleaned if cleaned.present?
          end
        else
          {}
        end
      end
    end

    # --- Gemini ---

    def build_prompt
      # Use default subforem instructions/community description for context
      community_description = default_community_description

      recent_articles = @user.articles.published.order(published_at: :desc).limit(2)
      articles_context = if recent_articles.any?
                           recent_articles.map.with_index(1) do |article, index|
                             body = article.body_markdown.to_s.first(1_200)
                             <<~ARTICLE
                               Article #{index}:
                               Title: #{article.title}
                               Body#{' (truncated)' if article.body_markdown.to_s.size > 1_200}: #{body}
                             ARTICLE
                           end.join("\n")
                         else
                           "No published articles available."
                         end

      profile_context = <<~PROFILE
        Name: #{@user.name}
        Username: #{@user.username}
        Summary: #{@user.profile&.summary}
        Website URL: #{@user.profile&.website_url}
        Location: #{@user.profile&.location}
        Published articles count: #{@user.articles.published.count}
        Published comments count: #{@user.comments.where(deleted: false).count}
      PROFILE

      if custom_profile_fields.any?
        custom_lines = custom_profile_fields.map { |key, value| "#{key.humanize}: #{value}" }.join("\n")
        profile_context = "#{profile_context}#{custom_lines}\n"
      end

      <<~PROMPT
        Analyze the following user profile and recent content. Return one moderation label from the list below and nothing else.

        **Community Context (Default Subforem):**
        #{community_description.presence || 'No community description provided.'}

        **Profile Context:**
        #{profile_context}

        **Recent Published Articles (if any):**
        #{articles_context}

        **Label Categories (choose one):**
        #{LABELS.join(', ')}

        **Guidelines:**
        - We are looking ONLY for *blatant, egregious spam bots or severe abuse*. Be extremely conservative: if there is any chance the profile belongs to a real person, developer, student, creator, or legitimate business/organization, choose `no_moderation_label`.
        - Use `clear_and_obvious_spam` ONLY for unmistakable, egregious commercial spam (such as black-hat SEO/backlink sellers, online casinos/gambling, adult/escort services, crypto recovery or loan-shark scams, pirated downloads/streaming, or fake customer-support phone numbers).
        - Do NOT use `clear_and_obvious_spam` for self-promotion, freelancers, agencies, startups, SaaS products, personal websites, portfolios, or off-topic businesses.
        - Developer handles, pseudonyms, studio/project names, and bios listing tech stacks, roles, or interests are normal and must be labeled `no_moderation_label`.
        - Use `clear_and_obvious_harmful` ONLY for severe, unmistakable abuse, exploitation, trafficking, or doxing.
        - Use `clear_and_obvious_inciting` ONLY for content that explicitly incites violence or extreme hostility.

        Return only the label.
      PROMPT
    end

    def parse_response(response)
      return "no_moderation_label" if response.blank?

      text = response.to_s
      cleaned = text.strip.gsub(/\A[`"'\s]+|[`"'\s.]+\z/, "")
      return cleaned if LABELS.include?(cleaned)

      lines = text.lines.map { |line| line.strip.gsub(/\A[`"'\s*-]+|[`"'\s.]+\z/, "") }.compact_blank
      exact_line = lines.reverse.detect { |line| LABELS.include?(line) }
      return exact_line if exact_line

      non_negated_matches = text.enum_for(:scan, /\b(#{Regexp.union(LABELS)})\b/).filter_map do
        label = Regexp.last_match(1)
        prefix = text[0...Regexp.last_match.begin(0)]
        negated = prefix.match?(
          /\b(?:not|no|isn't|isnt|never|without|rather\s+than)\s+(?:[`"']|\b(?:a|an|the|label)\b\s*)*\z/i,
        )
        label unless negated
      end

      non_negated_matches.last || "no_moderation_label"
    end
  end
end
