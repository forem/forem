# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.0].define(version: 2026_12_23_170000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "citext"
  enable_extension "ltree"
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pg_trgm"
  enable_extension "pgcrypto"
  enable_extension "unaccent"
  enable_extension "vector"

  create_table "agent_page_reads", force: :cascade do |t|
    t.string "agent"
    t.string "agent_type", null: false
    t.bigint "article_id"
    t.string "content_format", null: false
    t.integer "counts_for", default: 1, null: false
    t.datetime "created_at", null: false
    t.string "page_type", null: false
    t.string "path"
    t.string "user_agent"
    t.index ["article_id", "created_at"], name: "index_agent_page_reads_on_article_id_and_created_at"
    t.index ["created_at"], name: "index_agent_page_reads_on_created_at"
  end

  create_table "agent_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.jsonb "curated_data", default: {}, null: false
    t.boolean "published", default: false, null: false
    t.string "s3_key"
    t.jsonb "session_metadata", default: {}, null: false
    t.jsonb "slices", default: [], null: false
    t.string "slug"
    t.string "title", null: false
    t.string "tool_name", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["slug"], name: "index_agent_sessions_on_slug", unique: true
    t.index ["tool_name"], name: "index_agent_sessions_on_tool_name"
    t.index ["user_id", "published"], name: "index_agent_sessions_on_user_id_and_published"
    t.index ["user_id"], name: "index_agent_sessions_on_user_id"
  end

  create_table "ahoy_events", force: :cascade do |t|
    t.string "name"
    t.jsonb "properties"
    t.datetime "time", precision: nil
    t.bigint "user_id"
    t.bigint "visit_id"
    t.index ["name", "time"], name: "index_ahoy_events_on_name_and_time"
    t.index ["properties"], name: "index_ahoy_events_on_properties", opclass: :jsonb_path_ops, using: :gin
    t.index ["user_id"], name: "index_ahoy_events_on_user_id"
    t.index ["visit_id"], name: "index_ahoy_events_on_visit_id"
  end

  create_table "ahoy_messages", force: :cascade do |t|
    t.datetime "clicked_at", precision: nil
    t.text "content"
    t.bigint "email_id"
    t.bigint "feedback_message_id"
    t.string "mailer"
    t.datetime "sent_at", precision: nil
    t.text "subject"
    t.text "to"
    t.string "token"
    t.bigint "user_id"
    t.string "user_type"
    t.string "utm_campaign"
    t.string "utm_content"
    t.string "utm_medium"
    t.string "utm_source"
    t.string "utm_term"
    t.index ["email_id"], name: "index_ahoy_messages_on_email_id"
    t.index ["feedback_message_id"], name: "index_ahoy_messages_on_feedback_message_id"
    t.index ["to"], name: "index_ahoy_messages_on_to"
    t.index ["token"], name: "index_ahoy_messages_on_token"
    t.index ["user_id", "mailer"], name: "index_ahoy_messages_on_user_id_and_mailer"
    t.index ["user_id", "user_type"], name: "index_ahoy_messages_on_user_id_and_user_type"
  end

  create_table "ahoy_visits", force: :cascade do |t|
    t.datetime "started_at", precision: nil
    t.bigint "user_id"
    t.bigint "user_visit_context_id"
    t.string "visit_token"
    t.string "visitor_token"
    t.index ["user_id"], name: "index_ahoy_visits_on_user_id"
    t.index ["user_visit_context_id"], name: "index_ahoy_visits_on_user_visit_context_id"
    t.index ["visit_token"], name: "index_ahoy_visits_on_visit_token", unique: true
    t.index ["visitor_token", "started_at"], name: "index_ahoy_visits_on_visitor_token_and_started_at"
  end

  create_table "ai_audits", force: :cascade do |t|
    t.bigint "affected_content_id"
    t.string "affected_content_type"
    t.bigint "affected_user_id"
    t.string "ai_model"
    t.integer "candidates_token_count"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.integer "latency_ms"
    t.integer "prompt_token_count"
    t.jsonb "request_body"
    t.jsonb "response_body"
    t.integer "retry_count"
    t.integer "status_code"
    t.integer "total_token_count"
    t.datetime "updated_at", null: false
    t.string "wrapper_object_class"
    t.string "wrapper_object_version"
    t.index ["affected_content_type", "affected_content_id"], name: "index_ai_audits_on_affected_content"
    t.index ["affected_user_id"], name: "index_ai_audits_on_affected_user_id"
  end

  create_table "announcements", force: :cascade do |t|
    t.string "banner_style"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "api_secrets", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.string "description", null: false
    t.string "secret"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["secret"], name: "index_api_secrets_on_secret", unique: true
    t.index ["user_id"], name: "index_api_secrets_on_user_id"
  end

  create_table "article_activities", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.datetime "created_at", null: false
    t.jsonb "daily_comments", default: {}, null: false
    t.jsonb "daily_page_views", default: {}, null: false
    t.jsonb "daily_reactions", default: {}, null: false
    t.jsonb "daily_referrers", default: {}, null: false
    t.datetime "last_aggregated_at"
    t.integer "total_comments", default: 0, null: false
    t.integer "total_page_views", default: 0, null: false
    t.integer "total_reactions", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["article_id"], name: "index_article_activities_on_article_id", unique: true
  end

  create_table "article_notices", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.text "body_markdown", null: false
    t.datetime "created_at", null: false
    t.bigint "owner_id"
    t.string "owner_type"
    t.string "placement", null: false
    t.text "processed_html", null: false
    t.datetime "updated_at", null: false
    t.index ["article_id", "placement"], name: "index_article_notices_on_article_id_and_placement"
    t.index ["owner_type", "owner_id"], name: "index_article_notices_on_owner"
    t.check_constraint "owner_type IS NULL AND owner_id IS NULL OR (owner_type::text = ANY (ARRAY['Organization'::character varying, 'User'::character varying]::text[])) AND owner_id IS NOT NULL", name: "check_article_notices_owner_consistency"
  end

  create_table "article_organization_references", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.datetime "created_at", null: false
    t.bigint "organization_id", null: false
    t.integer "source", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["article_id", "organization_id", "source"], name: "index_article_org_refs_on_article_org_and_source", unique: true
    t.index ["organization_id"], name: "index_article_organization_references_on_organization_id"
  end

  create_table "articles", force: :cascade do |t|
    t.integer "ai_disclosure_level", default: 0, null: false
    t.text "ai_summary"
    t.datetime "ai_summary_generated_at"
    t.string "ai_summary_prompt_version"
    t.boolean "any_comments_hidden", default: false
    t.boolean "approved", default: false
    t.boolean "archived", default: false
    t.integer "article_notices_count", default: 0, null: false
    t.integer "automod_label", default: 0, null: false
    t.integer "baseline_score", default: 0, null: false
    t.text "body_html"
    t.text "body_markdown"
    t.string "cached_label_list", default: [], array: true
    t.text "cached_organization"
    t.string "cached_tag_list"
    t.text "cached_user"
    t.string "cached_user_name"
    t.string "cached_user_username"
    t.string "canonical_url"
    t.float "clickbait_score", default: 0.0
    t.bigint "co_author_ids", default: [], array: true
    t.bigint "collection_id"
    t.integer "comment_score", default: 0
    t.string "comment_template"
    t.integer "comments_count", default: 0, null: false
    t.float "compellingness_score", default: 0.0, null: false
    t.datetime "created_at", precision: nil, null: false
    t.integer "created_via"
    t.datetime "crossposted_at", precision: nil
    t.string "description"
    t.integer "displayed_comments_count"
    t.datetime "edited_at", precision: nil
    t.boolean "email_digest_eligible", default: true
    t.bigint "event_id"
    t.float "experience_level_rating", default: 5.0
    t.float "experience_level_rating_distribution", default: 5.0
    t.datetime "favorited_at"
    t.bigint "favorited_by_user_id"
    t.boolean "featured", default: false
    t.integer "feed_clicks_count", default: 0
    t.integer "feed_impressions_count", default: 0
    t.string "feed_source_url"
    t.float "feed_success_score", default: 0.0, null: false
    t.jsonb "hidden_billboard_locations", default: [], null: false
    t.integer "hotness_score", default: 0
    t.string "language"
    t.datetime "last_comment_at", precision: nil, default: "2017-01-01 05:00:00"
    t.datetime "last_experience_level_rating_at", precision: nil
    t.string "main_image"
    t.string "main_image_background_hex_color", default: "#dddddd"
    t.boolean "main_image_from_frontmatter", default: false
    t.integer "main_image_height", default: 420
    t.datetime "marked_as_spam_at"
    t.integer "max_score", default: 0
    t.integer "nth_published_by_author", default: 0
    t.integer "organic_page_views_count", default: 0
    t.integer "organic_page_views_past_month_count", default: 0
    t.integer "organic_page_views_past_week_count", default: 0
    t.bigint "organization_id"
    t.datetime "originally_published_at", precision: nil
    t.integer "page_views_count", default: 0
    t.string "password"
    t.string "path"
    t.integer "positive_reactions_count", default: 0, null: false
    t.integer "previous_positive_reactions_count", default: 0
    t.integer "previous_public_reactions_count", default: 0, null: false
    t.jsonb "private_submission_data", default: {}, null: false
    t.integer "privileged_users_reaction_points_sum", default: 0
    t.text "processed_html"
    t.integer "public_reactions_count", default: 0, null: false
    t.boolean "published", default: false
    t.datetime "published_at", precision: nil
    t.boolean "published_from_feed", default: false
    t.integer "rating_votes_count", default: 0, null: false
    t.integer "reactions_count", default: 0, null: false
    t.tsvector "reading_list_document"
    t.integer "reading_time", default: 0
    t.boolean "receive_notifications", default: true
    t.integer "score", default: 0
    t.string "search_optimized_description_replacement"
    t.string "search_optimized_title_preamble"
    t.vector "semantic_embedding", limit: 768
    t.boolean "show_comments", default: true
    t.text "slug"
    t.string "social_image"
    t.bigint "subforem_id"
    t.text "tags_array", default: [], array: true
    t.string "title"
    t.integer "type_of", default: 0
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.integer "user_subscriptions_count", default: 0, null: false
    t.string "video"
    t.string "video_closed_caption_track_url"
    t.string "video_code"
    t.float "video_duration_in_seconds", default: 0.0
    t.string "video_source_url"
    t.string "video_state"
    t.string "video_thumbnail_url"
    t.index ["ai_disclosure_level"], name: "index_articles_on_ai_disclosure_level"
    t.index ["cached_label_list"], name: "index_articles_on_cached_label_list", using: :gin
    t.index ["cached_tag_list"], name: "index_articles_on_cached_tag_list", opclass: :gin_trgm_ops, using: :gin
    t.index ["canonical_url"], name: "index_articles_on_canonical_url", unique: true, where: "(published IS TRUE)"
    t.index ["collection_id"], name: "index_articles_on_collection_id"
    t.index ["comment_score"], name: "index_articles_on_comment_score"
    t.index ["comments_count"], name: "index_articles_on_comments_count"
    t.index ["event_id", "published", "hotness_score", "published_at"], name: "index_articles_on_event_id_published_hotness_published_at", order: { hotness_score: :desc, published_at: :desc }, where: "(event_id IS NOT NULL)"
    t.index ["favorited_by_user_id"], name: "index_articles_on_favorited_by_user_id"
    t.index ["featured", "published", "published_at"], name: "index_articles_on_featured_published_published_at", order: { published_at: :desc }, where: "(published = true)"
    t.index ["feed_source_url"], name: "index_articles_on_feed_source_url", unique: true, where: "(published IS TRUE)"
    t.index ["feed_source_url"], name: "index_articles_on_feed_source_url_unscoped"
    t.index ["hotness_score", "comments_count"], name: "index_articles_on_hotness_score_and_comments_count"
    t.index ["hotness_score"], name: "index_articles_on_hotness_score"
    t.index ["hotness_score"], name: "index_articles_on_hotness_score_for_approved_published", order: :desc, where: "((published = true) AND (approved = true))"
    t.index ["hotness_score"], name: "index_articles_on_hotness_score_for_featured_published", order: :desc, where: "((published = true) AND (featured = true))"
    t.index ["id"], name: "index_articles_negative_prev_public_reactions_count", where: "(previous_public_reactions_count < 0)"
    t.index ["id"], name: "index_articles_negative_public_reactions_count", where: "(public_reactions_count < 0)"
    t.index ["language"], name: "index_articles_on_language"
    t.index ["organic_page_views_past_month_count"], name: "index_articles_on_organic_page_views_past_month_count"
    t.index ["organization_id", "published_at"], name: "index_articles_on_org_id_and_published_at_for_published", order: { published_at: :desc }, where: "((published = true) AND (organization_id IS NOT NULL))"
    t.index ["organization_id"], name: "index_articles_on_organization_id"
    t.index ["path"], name: "index_articles_on_path"
    t.index ["public_reactions_count"], name: "index_articles_on_public_reactions_count", order: :desc
    t.index ["published", "canonical_url"], name: "index_articles_on_published_and_canonical_url"
    t.index ["published", "nth_published_by_author"], name: "index_articles_on_published_nth_published_by_author"
    t.index ["published", "score", "published_at"], name: "index_articles_on_published_score_published_at_for_moderation"
    t.index ["published"], name: "index_articles_on_published"
    t.index ["published_at", "score"], name: "index_articles_on_published_at_and_score", order: { published_at: :desc }, where: "(published = true)"
    t.index ["published_at"], name: "index_articles_on_published_at"
    t.index ["published_at"], name: "index_articles_on_published_at_for_suggest_stickies", where: "((published = true) AND ((score > 25) OR (comment_score > 15)))"
    t.index ["reading_list_document"], name: "index_articles_on_reading_list_document", using: :gin
    t.index ["semantic_embedding"], name: "index_articles_on_semantic_embedding", opclass: :vector_cosine_ops, using: :hnsw
    t.index ["slug", "user_id"], name: "index_articles_on_slug_and_user_id", unique: true
    t.index ["subforem_id", "published", "score", "published_at"], name: "index_articles_on_subforem_published_score_published_at"
    t.index ["subforem_id"], name: "index_articles_on_subforem_id"
    t.index ["tags_array"], name: "index_articles_on_tags_array", using: :gin
    t.index ["type_of", "published", "score", "published_at"], name: "index_articles_on_type_of_published_score_published_at", order: { published_at: :desc }, where: "(published = true)"
    t.index ["type_of"], name: "index_articles_on_type_of"
    t.index ["user_id", "published", "score", "published_at"], name: "index_articles_on_user_id_published_score_published_at", order: { published_at: :desc }, where: "(published = true)"
    t.index ["user_id", "published_at"], name: "index_articles_on_user_id_and_published_at_for_published", order: { published_at: :desc }, where: "(published = true)"
    t.index ["user_id"], name: "index_articles_on_user_id"
    t.check_constraint "previous_public_reactions_count >= 0", name: "check_articles_previous_public_reactions_count_non_negative"
    t.check_constraint "public_reactions_count >= 0", name: "check_articles_public_reactions_count_non_negative"
  end

  add_check_constraint "articles", "marked_as_spam_at IS NULL OR published = false", name: "check_articles_marked_as_spam_unpublished", validate: false

  create_table "audience_segments", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "draft_author_id"
    t.bigint "members_count", default: 0, null: false
    t.bigint "membership_revision", default: 0, null: false
    t.string "name"
    t.integer "review_state", default: 0, null: false
    t.integer "type_of"
    t.datetime "updated_at", null: false
  end

  create_table "audit_logs", force: :cascade do |t|
    t.string "category"
    t.datetime "created_at", precision: nil, null: false
    t.jsonb "data", default: {}, null: false
    t.string "roles", array: true
    t.string "slug"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["created_at"], name: "index_audit_logs_on_created_at_brin", using: :brin
    t.index ["data"], name: "index_audit_logs_on_data", using: :gin
    t.index "((data ->> 'target_user_id'::text))", name: "index_audit_logs_on_unpublish_all_target_user_id", where: "((slug)::text = ANY ((ARRAY['api_user_unpublish'::character varying, 'unpublish_all_articles'::character varying])::text[]))"
    t.index ["user_id"], name: "index_audit_logs_on_user_id"
  end

  create_table "badge_achievements", force: :cascade do |t|
    t.bigint "badge_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.boolean "include_default_description", default: true, null: false
    t.jsonb "metadata", default: {}, null: false
    t.bigint "rewarder_id"
    t.text "rewarding_context_message"
    t.text "rewarding_context_message_markdown"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id", null: false
    t.index ["rewarder_id"], name: "index_badge_achievements_on_rewarder_id", where: "(rewarder_id IS NOT NULL)"
    t.index ["user_id", "badge_id"], name: "index_badge_achievements_on_user_id_and_badge_id"
    t.index ["user_id", "id", "badge_id"], name: "index_badge_achievements_on_user_id_id_desc_and_badge_id", order: { id: :desc }
  end

  create_table "badges", force: :cascade do |t|
    t.boolean "allow_multiple_awards", default: false, null: false
    t.string "badge_image"
    t.integer "bonus_weight", default: 0
    t.datetime "created_at", precision: nil, null: false
    t.integer "credits_awarded", default: 0, null: false
    t.string "description", null: false
    t.date "last_weekly_tag_award_on"
    t.string "slug", null: false
    t.string "title", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["slug"], name: "index_badges_on_slug", unique: true
    t.index ["title"], name: "index_badges_on_title", unique: true
  end

  create_table "banished_users", force: :cascade do |t|
    t.bigint "banished_by_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "username"
    t.index ["banished_by_id"], name: "index_banished_users_on_banished_by_id"
    t.index ["username"], name: "index_banished_users_on_username", unique: true
  end

  create_table "billboard_campaigns", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.float "delivery_throttle_rate", default: 1.0, null: false
    t.datetime "expires_at"
    t.integer "ideal_daily_impressions", default: 0, null: false
    t.integer "max_clicks_count", default: 0, null: false
    t.integer "max_impressions_count", default: 0, null: false
    t.string "name", null: false
    t.bigint "organization_id"
    t.datetime "updated_at", null: false
    t.index ["ideal_daily_impressions"], name: "idx_billboard_campaigns_on_ideal_daily_impressions", where: "(ideal_daily_impressions > 0)"
    t.index ["organization_id"], name: "index_billboard_campaigns_on_organization_id"
  end

  create_table "billboard_placement_area_configs", force: :cascade do |t|
    t.integer "cache_expiry_seconds", default: 180, null: false
    t.datetime "created_at", null: false
    t.boolean "fully_cached", default: false, null: false
    t.boolean "hidden_by_default", default: false, null: false
    t.string "placement_area", null: false
    t.jsonb "selection_weights", default: {}, null: false
    t.integer "signed_in_rate", default: 100, null: false
    t.integer "signed_out_rate", default: 100, null: false
    t.datetime "updated_at", null: false
    t.index ["placement_area"], name: "index_billboard_placement_area_configs_on_placement_area", unique: true
  end

  create_table "blazer_audits", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.string "data_source"
    t.bigint "query_id"
    t.text "statement"
    t.bigint "user_id"
    t.index ["query_id"], name: "index_blazer_audits_on_query_id"
    t.index ["user_id"], name: "index_blazer_audits_on_user_id"
  end

  create_table "blazer_checks", force: :cascade do |t|
    t.string "check_type"
    t.datetime "created_at", precision: nil, null: false
    t.bigint "creator_id"
    t.text "emails"
    t.datetime "last_run_at", precision: nil
    t.text "message"
    t.bigint "query_id"
    t.string "schedule"
    t.text "slack_channels"
    t.string "state"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["creator_id"], name: "index_blazer_checks_on_creator_id"
    t.index ["query_id"], name: "index_blazer_checks_on_query_id"
  end

  create_table "blazer_dashboard_queries", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "dashboard_id"
    t.integer "position"
    t.bigint "query_id"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["dashboard_id"], name: "index_blazer_dashboard_queries_on_dashboard_id"
    t.index ["query_id"], name: "index_blazer_dashboard_queries_on_query_id"
  end

  create_table "blazer_dashboards", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "creator_id"
    t.text "name"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["creator_id"], name: "index_blazer_dashboards_on_creator_id"
  end

  create_table "blazer_queries", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "creator_id"
    t.string "data_source"
    t.text "description"
    t.string "name"
    t.text "statement"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["creator_id"], name: "index_blazer_queries_on_creator_id"
  end

  create_table "blocked_email_domains", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "domain"
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_blocked_email_domains_on_domain", unique: true
  end

  create_table "broadcasts", force: :cascade do |t|
    t.boolean "active", default: false
    t.datetime "active_status_updated_at", precision: nil
    t.string "banner_style"
    t.text "body_markdown"
    t.bigint "broadcastable_id"
    t.string "broadcastable_type"
    t.datetime "created_at", precision: nil
    t.text "processed_html"
    t.string "title"
    t.string "type_of"
    t.datetime "updated_at", precision: nil
    t.index ["broadcastable_type", "broadcastable_id"], name: "index_broadcasts_on_broadcastable_type_and_broadcastable_id", unique: true
    t.index ["title", "type_of"], name: "index_broadcasts_on_title_and_type_of", unique: true
  end

  create_table "classified_listing_categories", force: :cascade do |t|
    t.integer "cost", null: false
    t.datetime "created_at", precision: nil, null: false
    t.string "name", null: false
    t.string "rules", null: false
    t.string "slug", null: false
    t.string "social_preview_color"
    t.string "social_preview_description"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["name"], name: "index_classified_listing_categories_on_name", unique: true
    t.index ["slug"], name: "index_classified_listing_categories_on_slug", unique: true
  end

  create_table "classified_listings", force: :cascade do |t|
    t.text "body_markdown"
    t.datetime "bumped_at", precision: nil
    t.string "cached_tag_list"
    t.bigint "classified_listing_category_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "expires_at", precision: nil
    t.string "location"
    t.bigint "organization_id"
    t.datetime "originally_published_at", precision: nil
    t.text "processed_html"
    t.boolean "published"
    t.string "slug"
    t.string "title"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index "(((((to_tsvector('simple'::regconfig, COALESCE(body_markdown, ''::text)) || to_tsvector('simple'::regconfig, COALESCE((cached_tag_list)::text, ''::text))) || to_tsvector('simple'::regconfig, COALESCE((location)::text, ''::text))) || to_tsvector('simple'::regconfig, COALESCE((slug)::text, ''::text))) || to_tsvector('simple'::regconfig, COALESCE((title)::text, ''::text))))", name: "index_classified_listings_on_search_fields_as_tsvector", using: :gin
    t.index ["classified_listing_category_id"], name: "index_classified_listings_on_classified_listing_category_id"
    t.index ["organization_id"], name: "index_classified_listings_on_organization_id"
    t.index ["published"], name: "index_classified_listings_on_published"
    t.index ["user_id"], name: "index_classified_listings_on_user_id"
  end

  create_table "co_author_invitations", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.datetime "created_at", null: false
    t.datetime "responded_at"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["article_id", "user_id"], name: "index_co_author_invitations_on_article_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_co_author_invitations_on_user_id"
  end

  create_table "collections", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.string "description"
    t.string "main_image"
    t.bigint "organization_id"
    t.boolean "published", default: false
    t.string "slug"
    t.string "social_image"
    t.string "title"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["organization_id"], name: "index_collections_on_organization_id"
    t.index ["slug", "organization_id"], name: "index_collections_on_slug_and_organization_id", unique: true, where: "(organization_id IS NOT NULL)"
    t.index ["slug", "user_id"], name: "index_collections_on_slug_and_user_id", unique: true, where: "(organization_id IS NULL)"
    t.index ["user_id"], name: "index_collections_on_user_id"
  end

  create_table "comments", force: :cascade do |t|
    t.integer "ai_disclosure_level", default: 0, null: false
    t.string "ancestry"
    t.text "body_html"
    t.text "body_markdown"
    t.bigint "commentable_id"
    t.string "commentable_type"
    t.datetime "created_at", precision: nil, null: false
    t.boolean "deleted", default: false
    t.boolean "edited", default: false
    t.datetime "edited_at", precision: nil
    t.datetime "favorited_at"
    t.bigint "favorited_by_user_id"
    t.boolean "hidden_by_commentable_user", default: false
    t.string "id_code"
    t.integer "markdown_character_count"
    t.integer "positive_reactions_count", default: 0, null: false
    t.text "processed_html"
    t.integer "public_reactions_count", default: 0, null: false
    t.integer "reactions_count", default: 0, null: false
    t.boolean "receive_notifications", default: true
    t.integer "score", default: 0
    t.vector "semantic_embedding", limit: 768
    t.integer "spaminess_rating", default: 0
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index "digest(body_markdown, 'sha512'::text), user_id, ancestry, commentable_id, commentable_type", name: "index_comments_on_body_markdown_user_ancestry_commentable", unique: true
    t.index "to_tsvector('simple'::regconfig, COALESCE(body_markdown, ''::text))", name: "index_comments_on_body_markdown_as_tsvector", using: :gin
    t.index ["ai_disclosure_level"], name: "index_comments_on_ai_disclosure_level"
    t.index ["ancestry"], name: "index_comments_on_ancestry"
    t.index ["ancestry"], name: "index_comments_on_ancestry_trgm", opclass: :gin_trgm_ops, using: :gin
    t.index ["commentable_id", "commentable_type", "created_at"], name: "index_comments_on_commentable_and_created_at"
    t.index ["commentable_id", "commentable_type"], name: "index_comments_on_commentable_id_and_commentable_type"
    t.index ["created_at"], name: "index_comments_on_created_at"
    t.index ["deleted"], name: "index_comments_on_deleted", where: "(deleted = false)"
    t.index ["favorited_by_user_id"], name: "index_comments_on_favorited_by_user_id"
    t.index ["hidden_by_commentable_user"], name: "index_comments_on_hidden_by_commentable_user", where: "(hidden_by_commentable_user = false)"
    t.index ["id"], name: "index_comments_negative_public_reactions_count", where: "(public_reactions_count < 0)"
    t.index ["public_reactions_count", "user_id"], name: "index_comments_on_public_reactions_count_for_beloved", where: "(public_reactions_count >= 25)"
    t.index ["score"], name: "index_comments_on_score"
    t.index ["semantic_embedding"], name: "index_comments_on_semantic_embedding", opclass: :vector_cosine_ops, using: :hnsw
    t.index ["user_id"], name: "index_comments_on_user_id"
    t.check_constraint "public_reactions_count >= 0", name: "check_comments_public_reactions_count_non_negative"
  end

  create_table "concept_accesses", force: :cascade do |t|
    t.bigint "concept_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["concept_id"], name: "index_concept_accesses_on_concept_id"
    t.index ["user_id", "concept_id"], name: "index_concept_accesses_on_user_id_and_concept_id", unique: true
  end

  create_table "concept_daily_metrics", force: :cascade do |t|
    t.integer "articles_count", default: 0, null: false
    t.integer "comments_count", default: 0, null: false
    t.bigint "concept_id", null: false
    t.datetime "created_at", null: false
    t.date "date", null: false
    t.integer "page_views", default: 0, null: false
    t.float "popularity_score", default: 0.0, null: false
    t.integer "reactions_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["concept_id", "date"], name: "index_concept_daily_metrics_uniqueness", unique: true
    t.index ["concept_id"], name: "index_concept_daily_metrics_on_concept_id"
    t.index ["date"], name: "index_concept_daily_metrics_on_date"
  end

  create_table "concept_memberships", force: :cascade do |t|
    t.bigint "concept_id", null: false
    t.datetime "created_at", null: false
    t.float "distance", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.datetime "updated_at", null: false
    t.index ["concept_id", "record_type", "record_id"], name: "index_concept_memberships_uniqueness", unique: true
    t.index ["concept_id"], name: "index_concept_memberships_on_concept_id"
    t.index ["record_type", "record_id"], name: "index_concept_memberships_on_record_type_and_record_id"
  end

  create_table "concepts", force: :cascade do |t|
    t.vector "anchor_embedding", limit: 768, null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.integer "max_lookback_days", default: 0, null: false
    t.string "name", null: false
    t.bigint "parent_id"
    t.float "score", default: 0.0, null: false
    t.float "similarity_threshold"
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.index ["anchor_embedding"], name: "index_concepts_on_anchor_embedding", opclass: :vector_cosine_ops, using: :hnsw
    t.index ["parent_id"], name: "index_concepts_on_parent_id"
    t.index ["slug"], name: "index_concepts_on_slug", unique: true
  end

  create_table "consumer_apps", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.string "app_bundle", null: false
    t.string "auth_key"
    t.datetime "created_at", null: false
    t.string "last_error"
    t.string "platform", null: false
    t.string "team_id"
    t.datetime "updated_at", null: false
    t.index ["app_bundle", "platform"], name: "index_consumer_apps_on_app_bundle_and_platform", unique: true
  end

  create_table "context_notes", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.text "body_markdown", null: false
    t.datetime "created_at", null: false
    t.text "processed_html", null: false
    t.bigint "tag_id"
    t.datetime "updated_at", null: false
    t.index ["article_id"], name: "index_context_notes_on_article_id"
    t.index ["tag_id"], name: "index_context_notes_on_tag_id"
  end

  create_table "context_notifications", force: :cascade do |t|
    t.string "action"
    t.integer "context_id"
    t.string "context_type"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["context_id", "context_type", "action"], name: "index_context_notification_on_context_and_action", unique: true
  end

  create_table "credits", force: :cascade do |t|
    t.float "cost", default: 0.0
    t.datetime "created_at", precision: nil, null: false
    t.bigint "organization_id"
    t.bigint "purchase_id"
    t.string "purchase_type"
    t.boolean "spent", default: false
    t.datetime "spent_at", precision: nil
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["purchase_id", "purchase_type"], name: "index_credits_on_purchase_id_and_purchase_type"
    t.index ["spent"], name: "index_credits_on_spent"
  end

  create_table "data_update_scripts", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.text "error"
    t.string "file_name"
    t.datetime "finished_at", precision: nil
    t.datetime "run_at", precision: nil
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["file_name"], name: "index_data_update_scripts_on_file_name", unique: true
  end

  create_table "devices", force: :cascade do |t|
    t.bigint "consumer_app_id"
    t.datetime "created_at", null: false
    t.string "platform", null: false
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["consumer_app_id"], name: "index_devices_on_consumer_app_id"
    t.index ["user_id", "token", "platform", "consumer_app_id"], name: "index_devices_on_user_id_and_token_and_platform_and_app", unique: true
  end

  create_table "discussion_locks", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.datetime "created_at", null: false
    t.bigint "locking_user_id", null: false
    t.text "notes"
    t.text "reason"
    t.datetime "updated_at", null: false
    t.index ["article_id"], name: "index_discussion_locks_on_article_id", unique: true
    t.index ["locking_user_id"], name: "index_discussion_locks_on_locking_user_id"
  end

  create_table "display_ad_events", force: :cascade do |t|
    t.integer "article_id"
    t.string "category"
    t.string "context_type"
    t.integer "counts_for", default: 1, null: false
    t.datetime "created_at", precision: nil, null: false
    t.bigint "display_ad_id"
    t.string "geolocation"
    t.integer "seconds_visible", default: 10, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "user_agent"
    t.bigint "user_id"
    t.index ["created_at"], name: "index_display_ad_events_on_created_at_brin", using: :brin
    t.index ["display_ad_id"], name: "index_display_ad_events_on_display_ad_id"
    t.index ["user_id"], name: "index_display_ad_events_on_user_id"
  end

  create_table "display_ads", force: :cascade do |t|
    t.boolean "approved", default: false
    t.integer "audience_segment_id"
    t.bigint "billboard_campaign_id"
    t.text "body_markdown"
    t.integer "browser_context", default: 0, null: false
    t.string "cached_tag_list"
    t.integer "clicks_count", default: 0
    t.string "color"
    t.datetime "content_updated_at"
    t.datetime "counts_tabulated_at"
    t.datetime "created_at", precision: nil, null: false
    t.integer "creator_id"
    t.string "custom_display_label"
    t.string "dismissal_sku"
    t.integer "display_to", default: 0, null: false
    t.bigint "event_id"
    t.integer "exclude_article_ids", default: [], array: true
    t.string "exclude_role_names", default: [], array: true
    t.boolean "exclude_survey_completions", default: false, null: false
    t.integer "exclude_survey_ids", default: [], null: false, array: true
    t.datetime "expires_at"
    t.integer "impressions_count", default: 0
    t.integer "include_subforem_ids", default: [], array: true
    t.boolean "isolate_content", default: false, null: false
    t.integer "max_clicks_count", default: 0, null: false
    t.integer "max_impressions_count", default: 0, null: false
    t.text "minimized_body_markdown"
    t.text "minimized_processed_html"
    t.string "name"
    t.bigint "organization_id"
    t.bigint "page_id"
    t.string "placement_area"
    t.bigint "prefer_paired_with_billboard_id"
    t.integer "preferred_article_ids", default: [], array: true
    t.boolean "priority", default: false
    t.text "processed_html"
    t.boolean "published", default: false
    t.integer "render_mode", default: 0
    t.boolean "requires_cookies", default: false
    t.integer "seconds_visible", default: 0, null: false
    t.integer "special_behavior", default: 0, null: false
    t.float "success_rate", default: 0.0
    t.text "tags_array", default: [], array: true
    t.ltree "target_geolocations", default: [], array: true
    t.string "target_role_names", default: [], array: true
    t.integer "template", default: 0
    t.integer "type_of", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.float "weight", default: 1.0, null: false
    t.index ["billboard_campaign_id"], name: "index_display_ads_on_billboard_campaign_id"
    t.index ["cached_tag_list"], name: "index_display_ads_on_cached_tag_list", opclass: :gin_trgm_ops, using: :gin
    t.index ["event_id"], name: "index_display_ads_on_event_id"
    t.index ["exclude_article_ids"], name: "index_display_ads_on_exclude_article_ids", using: :gin
    t.index ["exclude_role_names"], name: "index_display_ads_on_exclude_role_names", using: :gin
    t.index ["exclude_survey_completions"], name: "idx_display_ads_survey_completions"
    t.index ["exclude_survey_ids"], name: "idx_display_ads_survey_ids", using: :gin
    t.index ["include_subforem_ids"], name: "index_display_ads_on_include_subforem_ids", using: :gin
    t.index ["organization_id"], name: "index_display_ads_on_organization_id"
    t.index ["page_id"], name: "index_display_ads_on_page_id"
    t.index ["placement_area", "success_rate"], name: "index_display_ads_on_placement_area_and_success_rate", order: { success_rate: :desc }, where: "((approved = true) AND (published = true))"
    t.index ["placement_area"], name: "index_display_ads_on_placement_area"
    t.index ["prefer_paired_with_billboard_id"], name: "index_display_ads_on_prefer_paired_with_billboard_id"
    t.index ["preferred_article_ids"], name: "index_display_ads_on_preferred_article_ids", using: :gin
    t.index ["tags_array"], name: "index_display_ads_on_tags_array", using: :gin
    t.index ["target_geolocations"], name: "gist_index_display_ads_on_target_geolocations", using: :gist
    t.index ["target_role_names"], name: "index_display_ads_on_target_role_names", using: :gin
  end

  create_table "email_authorizations", force: :cascade do |t|
    t.string "confirmation_token"
    t.datetime "created_at", precision: nil, null: false
    t.jsonb "json_data", default: {}, null: false
    t.string "type_of", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.datetime "verified_at", precision: nil
    t.index ["user_id"], name: "index_email_authorizations_on_user_id"
  end

  create_table "emails", force: :cascade do |t|
    t.bigint "audience_segment_id"
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.text "custom_footer_html"
    t.integer "drip_day", default: 0
    t.bigint "event_id"
    t.bigint "onboarding_subforem_id"
    t.boolean "override_footer_html", default: false, null: false
    t.integer "status", default: 0
    t.string "subject", null: false
    t.string "targeted_tags", default: [], array: true
    t.integer "type_of", default: 0
    t.datetime "updated_at", null: false
    t.bigint "user_query_id"
    t.text "variables"
    t.index ["audience_segment_id"], name: "index_emails_on_audience_segment_id"
    t.index ["event_id"], name: "index_emails_on_event_id"
    t.index ["onboarding_subforem_id"], name: "index_emails_on_onboarding_subforem_id"
    t.index ["user_query_id"], name: "index_emails_on_user_query_id"
  end

  create_table "event_memberships", force: :cascade do |t|
    t.bigint "child_event_id", null: false
    t.datetime "created_at", null: false
    t.boolean "featured", default: false, null: false
    t.bigint "parent_event_id", null: false
    t.integer "position", default: 0, null: false
    t.string "role", limit: 64
    t.datetime "updated_at", null: false
    t.index ["child_event_id", "parent_event_id"], name: "index_event_memberships_on_child_and_parent"
    t.index ["parent_event_id", "child_event_id"], name: "index_event_memberships_on_parent_and_child", unique: true
    t.index ["parent_event_id", "position", "id"], name: "index_event_memberships_on_parent_position_id"
    t.check_constraint "parent_event_id <> child_event_id", name: "event_memberships_no_self_reference"
  end

  create_table "event_signups", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "event_id", null: false
    t.boolean "notified_1_day_before", default: false, null: false
    t.boolean "notified_1_hour_before", default: false, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["event_id"], name: "index_event_signups_on_event_id"
    t.index ["notified_1_day_before"], name: "index_event_signups_on_notified_1_day_before"
    t.index ["notified_1_hour_before"], name: "index_event_signups_on_notified_1_hour_before"
    t.index ["user_id", "event_id"], name: "index_event_signups_on_user_id_and_event_id", unique: true
    t.index ["user_id"], name: "index_event_signups_on_user_id"
  end

  create_table "event_speakers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "display_name", null: false
    t.bigint "event_id", null: false
    t.decimal "match_confidence", precision: 4, scale: 3
    t.integer "position", default: 0, null: false
    t.string "role"
    t.string "source_speaker_key"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["event_id", "position", "id"], name: "index_event_speakers_on_event_id_position_and_id"
    t.index ["event_id", "user_id"], name: "index_event_speakers_on_event_id_and_user_id", unique: true, where: "(user_id IS NOT NULL)"
    t.index ["user_id", "status"], name: "index_event_speakers_on_user_id_and_status", where: "(user_id IS NOT NULL)"
    t.check_constraint "\"position\" >= 0", name: "event_speakers_position_non_negative"
    t.check_constraint "match_confidence IS NULL OR match_confidence >= 0::numeric AND match_confidence <= 1::numeric", name: "event_speakers_match_confidence_range"
  end

  create_table "events", force: :cascade do |t|
    t.boolean "allow_articles", default: false, null: false
    t.string "banner_image"
    t.string "bg_color_hex"
    t.text "body_markdown"
    t.integer "broadcast_config", default: 0
    t.datetime "broadcast_ended_at"
    t.string "cached_tag_list"
    t.string "cover_image"
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}
    t.boolean "delegate_to_page", default: false, null: false
    t.text "description"
    t.boolean "elevated", default: false, null: false
    t.datetime "end_time", null: false
    t.string "event_name_slug", null: false
    t.string "event_variation_slug", null: false
    t.text "full_details"
    t.boolean "manual_broadcast_end", default: false, null: false
    t.bigint "organization_id"
    t.bigint "page_id"
    t.string "primary_stream_url"
    t.boolean "priority_elevation", default: false, null: false
    t.text "processed_html"
    t.boolean "published", default: false
    t.datetime "start_time", null: false
    t.text "tags_array", default: [], array: true
    t.string "title", null: false
    t.integer "type_of", default: 0
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["end_time", "start_time"], name: "index_events_on_end_time_and_start_time_elevated_published", where: "((published = true) AND (elevated = true))"
    t.index ["event_name_slug", "event_variation_slug"], name: "index_events_on_event_name_slug_and_event_variation_slug", unique: true
    t.index ["organization_id"], name: "index_events_on_organization_id"
    t.index ["page_id"], name: "index_events_on_page_id"
    t.index ["start_time", "end_time"], name: "index_events_on_start_time_and_end_time_published", where: "(published = true)"
    t.index ["tags_array"], name: "index_events_on_tags_array", using: :gin
    t.index ["user_id"], name: "index_events_on_user_id"
    t.check_constraint "broadcast_config IS NOT NULL", name: "events_broadcast_config_null"
  end

  create_table "feed_config_assignments", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.bigint "feed_config_id"
    t.datetime "last_rewarded_at"
    t.integer "repeat_visits_count", default: 0, null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["feed_config_id"], name: "index_feed_config_assignments_on_feed_config_id"
    t.index ["subforem_id"], name: "index_feed_config_assignments_on_subforem_id"
    t.index ["user_id", "subforem_id"], name: "index_feed_config_assignments_on_user_id_and_subforem_id", unique: true, where: "(subforem_id IS NOT NULL)"
    t.index ["user_id"], name: "index_feed_config_assignments_on_unscoped_user", unique: true, where: "(subforem_id IS NULL)"
  end

  create_table "feed_configs", force: :cascade do |t|
    t.float "ai_disclosure_matching_weight", default: 0.0, null: false
    t.integer "all_time_tag_count_max", default: 0
    t.integer "all_time_tag_count_min", default: 0
    t.boolean "archived", default: false, null: false
    t.float "autonomous_ai_penalty_weight", default: 0.0, null: false
    t.float "clickbait_score_weight", default: 0.0, null: false
    t.float "comment_recency_weight", default: 1.0
    t.float "comment_score_weight", default: 1.0
    t.float "compellingness_score_weight", default: 0.0, null: false
    t.datetime "created_at", null: false
    t.float "favorited_weight", default: 0.0, null: false
    t.float "featured_weight", default: 0.0, null: false
    t.bigint "feed_impression_users_count", default: 0, null: false
    t.bigint "feed_impressions_count", default: 0
    t.integer "feed_lookback_hours", default: 0, null: false
    t.float "feed_repeat_visit_discount", default: 0.0, null: false
    t.bigint "feed_repeat_visits_count", default: 0, null: false
    t.float "feed_success_score", default: 0.0
    t.float "feed_success_weight", default: 1.0
    t.float "follow_status_weight", default: 0.0, null: false
    t.float "general_past_day_bonus_weight", default: 0.0, null: false
    t.float "label_match_weight", default: 1.0
    t.float "language_match_weight", default: 1.0, null: false
    t.float "lookback_window_weight", default: 1.0
    t.float "organization_follow_weight", default: 1.0
    t.float "precomputed_selections_weight", default: 1.0
    t.float "published_at_diversity_weight", default: 0.0, null: false
    t.float "published_today_weight", default: 0.0, null: false
    t.float "randomness_weight", default: 0.0, null: false
    t.float "recency_weight", default: 1.0
    t.float "recent_article_suppression_rate", default: 0.0, null: false
    t.float "recent_page_views_shuffle_weight", default: 0.0, null: false
    t.float "recent_subforem_weight", default: 0.0, null: false
    t.integer "recent_tag_count_max", default: 0
    t.integer "recent_tag_count_min", default: 0
    t.float "recently_active_past_day_bonus_weight", default: 0.0, null: false
    t.float "score_weight", default: 1.0
    t.integer "semantic_candidate_limit", default: 200, null: false
    t.float "semantic_similarity_weight", default: 0.0, null: false
    t.float "shuffle_weight", default: 0.0, null: false
    t.float "status_weight", default: 0.0, null: false
    t.float "subforem_follow_weight", default: 0.0, null: false
    t.float "tag_follow_weight", default: 1.0
    t.integer "targeting_bucket", default: 0, null: false
    t.datetime "updated_at", null: false
    t.float "user_follow_weight", default: 1.0
    t.index ["feed_success_score"], name: "index_feed_configs_on_active_feed_success_score", order: :desc, where: "(archived = false)"
    t.index ["targeting_bucket", "feed_success_score"], name: "index_feed_configs_on_active_bucket_and_success_score", order: :desc, where: "(archived = false)"
  end

  create_table "feed_event_receipts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
  end

  create_table "feed_events", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.integer "article_position"
    t.integer "category", null: false
    t.string "context_type", null: false
    t.integer "counts_for", default: 1, null: false
    t.datetime "created_at", null: false
    t.uuid "event_id"
    t.bigint "feed_config_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["article_id", "user_id", "category"], name: "index_feed_events_on_article_user_and_category"
    t.index ["article_id"], name: "index_feed_events_on_article_id"
    t.index ["created_at"], name: "index_feed_events_on_created_at"
    t.index ["event_id"], name: "index_feed_events_on_event_id", unique: true, where: "(event_id IS NOT NULL)"
    t.index ["feed_config_id"], name: "index_feed_events_on_feed_config_id"
    t.index ["user_id"], name: "index_feed_events_on_user_id"
  end

  create_table "feed_import_items", force: :cascade do |t|
    t.bigint "article_id"
    t.datetime "created_at", null: false
    t.string "error_message"
    t.bigint "feed_import_log_id", null: false
    t.string "feed_item_title"
    t.string "feed_item_url", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["article_id"], name: "index_feed_import_items_on_article_id"
    t.index ["feed_import_log_id"], name: "index_feed_import_items_on_feed_import_log_id"
    t.index ["feed_import_log_id", "status"], name: "index_feed_import_items_on_feed_import_log_id_and_status"
  end

  create_table "feed_import_logs", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.float "duration_seconds"
    t.string "error_message"
    t.bigint "feed_source_id"
    t.string "feed_url"
    t.integer "http_status_code"
    t.integer "items_failed", default: 0
    t.integer "items_imported", default: 0
    t.integer "items_in_feed", default: 0
    t.integer "items_skipped", default: 0
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["created_at"], name: "index_feed_import_logs_on_created_at"
    t.index ["feed_source_id"], name: "index_feed_import_logs_on_feed_source_id"
    t.index ["user_id", "created_at"], name: "index_feed_import_logs_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_feed_import_logs_on_user_id"
  end

  create_table "feed_sources", force: :cascade do |t|
    t.bigint "author_user_id"
    t.integer "consecutive_failures", default: 0, null: false
    t.datetime "created_at", null: false
    t.string "feed_url", limit: 500, null: false
    t.datetime "last_fetched_at"
    t.boolean "mark_canonical", default: true, null: false
    t.string "name", limit: 100
    t.bigint "organization_id"
    t.boolean "referential_link", default: false, null: false
    t.integer "status", default: 0, null: false
    t.string "status_message"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["organization_id"], name: "index_feed_sources_on_organization_id"
    t.index ["user_id", "feed_url"], name: "index_feed_sources_on_user_id_and_feed_url", unique: true
    t.index ["user_id"], name: "index_feed_sources_on_user_id"
  end

  create_table "feedback_messages", force: :cascade do |t|
    t.bigint "affected_id"
    t.string "category"
    t.datetime "created_at", precision: nil
    t.string "feedback_type"
    t.text "message"
    t.bigint "offender_id"
    t.bigint "reported_id"
    t.string "reported_type"
    t.string "reported_url"
    t.bigint "reporter_id"
    t.string "status", default: "Open"
    t.datetime "updated_at", precision: nil
    t.index ["affected_id"], name: "index_feedback_messages_on_affected_id"
    t.index ["offender_id"], name: "index_feedback_messages_on_offender_id"
    t.index ["reporter_id"], name: "index_feedback_messages_on_reporter_id"
    t.index ["status"], name: "index_feedback_messages_on_status"
  end

  create_table "field_test_events", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.bigint "field_test_membership_id"
    t.string "name"
    t.index ["created_at"], name: "index_field_test_events_on_created_at_brin", using: :brin
    t.index ["field_test_membership_id"], name: "index_field_test_events_on_field_test_membership_id"
  end

  create_table "field_test_memberships", force: :cascade do |t|
    t.boolean "converted", default: false
    t.datetime "created_at", precision: nil
    t.string "experiment"
    t.string "participant_id"
    t.string "participant_type"
    t.string "variant"
    t.index ["experiment", "created_at"], name: "index_field_test_memberships_on_experiment_and_created_at"
    t.index ["participant_type", "participant_id", "experiment"], name: "index_field_test_memberships_on_participant", unique: true
  end

  create_table "flag_appeals", force: :cascade do |t|
    t.float "ai_confidence_score"
    t.integer "ai_recommendation", default: 1, null: false
    t.text "ai_summary"
    t.bigint "appealable_id", null: false
    t.string "appealable_type", null: false
    t.datetime "created_at", null: false
    t.text "reason", null: false
    t.bigint "resolved_by_id"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["appealable_type", "appealable_id"], name: "index_flag_appeals_on_appealable"
    t.index ["resolved_by_id"], name: "index_flag_appeals_on_resolved_by_id"
    t.index ["status"], name: "index_flag_appeals_on_status"
    t.index ["user_id", "appealable_type", "appealable_id"], name: "index_flag_appeals_on_pending_user_target", unique: true, where: "(status = ANY (ARRAY[0, 1]))"
    t.index ["user_id"], name: "index_flag_appeals_on_user_id"
  end

  create_table "flipper_features", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.string "key", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["key"], name: "index_flipper_features_on_key", unique: true
  end

  create_table "flipper_gates", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.string "feature_key", null: false
    t.string "key", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "value"
    t.index ["feature_key", "key", "value"], name: "index_flipper_gates_on_feature_key_and_key_and_value", unique: true
  end

  create_table "follows", force: :cascade do |t|
    t.boolean "blocked", default: false, null: false
    t.datetime "created_at", precision: nil
    t.float "explicit_points", default: 1.0
    t.bigint "followable_id", null: false
    t.string "followable_type", null: false
    t.bigint "follower_id", null: false
    t.string "follower_type", null: false
    t.float "implicit_points", default: 0.0
    t.float "points", default: 1.0
    t.string "subscription_status", default: "all_articles", null: false
    t.datetime "updated_at", precision: nil
    t.index ["created_at"], name: "index_follows_on_created_at"
    t.index ["followable_id", "followable_type", "follower_id", "follower_type"], name: "index_follows_on_followable_and_follower", unique: true
    t.index ["followable_id", "followable_type"], name: "fk_followables"
    t.index ["followable_type", "followable_id", "blocked", "created_at"], name: "index_follows_on_followable_blocked_and_created_at"
    t.index ["follower_id", "follower_type"], name: "fk_follows"
    t.index ["follower_id"], name: "index_follows_on_follower_id_for_tags", where: "((followable_type)::text = 'ActsAsTaggableOn::Tag'::text)"
  end

  create_table "github_issues", force: :cascade do |t|
    t.string "category"
    t.datetime "created_at", precision: nil, null: false
    t.string "issue_serialized", default: "--- {}\n"
    t.string "processed_html"
    t.datetime "updated_at", precision: nil, null: false
    t.string "url"
    t.index ["url"], name: "index_github_issues_on_url", unique: true
  end

  create_table "github_repos", force: :cascade do |t|
    t.string "additional_note"
    t.integer "bytes_size"
    t.datetime "created_at", precision: nil, null: false
    t.string "description"
    t.boolean "featured", default: false
    t.boolean "fork", default: false
    t.bigint "github_id_code"
    t.text "info_hash", default: "--- {}\n"
    t.string "language"
    t.string "name"
    t.integer "priority", default: 0
    t.integer "stargazers_count"
    t.datetime "updated_at", precision: nil, null: false
    t.string "url"
    t.bigint "user_id"
    t.integer "watchers_count"
    t.index ["github_id_code"], name: "index_github_repos_on_github_id_code", unique: true
    t.index ["url"], name: "index_github_repos_on_url", unique: true
    t.index ["user_id", "featured"], name: "index_github_repos_on_user_id_and_featured"
  end

  create_table "html_variants", force: :cascade do |t|
    t.boolean "approved", default: false
    t.datetime "created_at", precision: nil, null: false
    t.string "group"
    t.text "html"
    t.string "name"
    t.boolean "published", default: false
    t.string "target_tag"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["name"], name: "index_html_variants_on_name", unique: true
  end

  create_table "identities", force: :cascade do |t|
    t.text "auth_data_dump"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "customerio_profile_requested_at"
    t.string "provider"
    t.string "secret"
    t.string "token"
    t.string "uid"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["provider", "uid"], name: "index_identities_on_provider_and_uid", unique: true
    t.index ["provider", "user_id"], name: "index_identities_on_provider_and_user_id", unique: true
  end

  create_table "labels", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "description"
    t.string "name", null: false
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.index ["slug"], name: "index_labels_on_slug", unique: true
  end

  create_table "lead_submissions", force: :cascade do |t|
    t.string "company"
    t.datetime "created_at", null: false
    t.string "email"
    t.string "job_title"
    t.string "name"
    t.bigint "organization_lead_form_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.string "username"
    t.index ["organization_lead_form_id", "user_id"], name: "idx_lead_submissions_form_user_unique", unique: true, where: "(user_id IS NOT NULL)"
    t.index ["organization_lead_form_id"], name: "index_lead_submissions_on_organization_lead_form_id"
    t.index ["user_id"], name: "index_lead_submissions_on_user_id"
  end

  create_table "linked_domains", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "host", null: false
    t.integer "manual_setting", default: 0, null: false
    t.integer "net_score", default: 0, null: false
    t.datetime "score_updated_at"
    t.datetime "updated_at", null: false
    t.index ["host"], name: "index_linked_domains_on_host", unique: true
  end

  create_table "liquid_embed_references", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "options"
    t.boolean "published", default: true, null: false
    t.datetime "published_at"
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.bigint "referenced_id"
    t.string "referenced_type"
    t.integer "score", default: 0, null: false
    t.string "tag_name", null: false
    t.datetime "updated_at", null: false
    t.string "url"
    t.index ["record_type", "record_id"], name: "index_liquid_embed_references_on_record"
    t.index ["referenced_type", "referenced_id"], name: "index_liquid_embed_references_on_referenced"
    t.index ["tag_name", "url"], name: "index_liquid_embed_references_on_tag_name_and_url"
  end

  create_table "media_stores", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "media_type", default: 0, null: false
    t.string "original_url", null: false
    t.string "output_url", null: false
    t.datetime "updated_at", null: false
    t.index ["original_url"], name: "index_media_stores_on_original_url", unique: true
  end

  create_table "mentions", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "mentionable_id"
    t.string "mentionable_type"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["mentionable_id", "mentionable_type"], name: "index_mentions_on_mentionable_id_and_mentionable_type"
    t.index ["mentionable_type", "created_at", "mentionable_id"], name: "index_mentions_on_mentionable_type_created_at_mentionable_id"
    t.index ["user_id", "mentionable_id", "mentionable_type"], name: "index_mentions_on_user_id_and_mentionable_id_mentionable_type", unique: true
  end

  create_table "navigation_links", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "display_only_when_signed_in", default: false
    t.integer "display_to", default: 0, null: false
    t.string "icon"
    t.string "image"
    t.string "name", null: false
    t.integer "position"
    t.integer "section", default: 0, null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.index ["subforem_id"], name: "index_navigation_links_on_subforem_id"
    t.index ["url", "name"], name: "index_navigation_links_on_url_and_name", unique: true
  end

  create_table "notes", force: :cascade do |t|
    t.bigint "author_id"
    t.text "content"
    t.datetime "created_at", precision: nil, null: false
    t.bigint "noteable_id"
    t.string "noteable_type"
    t.string "reason"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["author_id"], name: "index_notes_on_author_id", where: "(author_id IS NOT NULL)"
    t.index ["noteable_type", "noteable_id", "created_at"], name: "index_notes_on_noteable_type_noteable_id_and_created_at", order: { created_at: :desc }
  end

  create_table "notification_subscriptions", force: :cascade do |t|
    t.text "config", default: "all_comments", null: false
    t.datetime "created_at", precision: nil, null: false
    t.bigint "notifiable_id", null: false
    t.string "notifiable_type", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id", null: false
    t.index ["notifiable_id", "notifiable_type", "config"], name: "index_notification_subscriptions_on_notifiable_and_config"
    t.index ["user_id", "id"], name: "index_notification_subscriptions_on_user_id_and_id"
    t.index ["user_id", "notifiable_type", "notifiable_id"], name: "idx_notification_subs_on_user_id_notifiable_type_notifiable_id", unique: true
  end

  create_table "notifications", force: :cascade do |t|
    t.string "action"
    t.datetime "created_at", precision: nil, null: false
    t.jsonb "json_data"
    t.bigint "notifiable_id"
    t.string "notifiable_type"
    t.datetime "notified_at", precision: nil
    t.bigint "organization_id"
    t.boolean "read", default: false
    t.datetime "read_at"
    t.bigint "subforem_id"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["created_at"], name: "index_notifications_on_created_at"
    t.index ["notifiable_id", "notifiable_type", "action"], name: "index_notifications_on_notifiable_id_notifiable_type_and_action"
    t.index ["notifiable_type"], name: "index_notifications_on_notifiable_type"
    t.index ["notified_at"], name: "index_notifications_on_notified_at"
    t.index ["organization_id", "notifiable_id", "notifiable_type", "action"], name: "index_notifications_on_org_notifiable_and_action_not_null", unique: true, where: "(action IS NOT NULL)"
    t.index ["organization_id", "notifiable_id", "notifiable_type"], name: "index_notifications_on_org_notifiable_action_is_null", unique: true, where: "(action IS NULL)"
    t.index ["organization_id"], name: "index_notifications_on_organization_id", where: "(organization_id IS NOT NULL)"
    t.index ["subforem_id"], name: "index_notifications_on_subforem_id"
    t.index ["user_id", "notifiable_id", "notifiable_type", "action"], name: "index_notifications_on_user_notifiable_and_action_not_null", unique: true, where: "(action IS NOT NULL)"
    t.index ["user_id", "notifiable_id", "notifiable_type"], name: "index_notifications_on_user_notifiable_action_is_null", unique: true, where: "(action IS NULL)"
    t.index ["user_id", "organization_id", "notifiable_id", "notifiable_type", "action"], name: "index_notifications_user_id_organization_id_notifiable_action", unique: true
    t.index ["user_id"], name: "index_notifications_on_user_id_unread", where: "(read = false)"
  end

  create_table "onboarding_checklists", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.jsonb "items", default: {}, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_onboarding_checklists_on_user_id", unique: true
  end

  create_table "organization_lead_forms", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.string "button_text", default: "Sign Up", null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.bigint "organization_id", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.index ["organization_id"], name: "index_organization_lead_forms_on_organization_id"
  end

  create_table "organization_memberships", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.string "invitation_token"
    t.bigint "organization_id", null: false
    t.string "type_of_user", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id", null: false
    t.index ["organization_id", "type_of_user"], name: "index_org_memberships_on_org_id_and_type_of_user"
    t.index ["invitation_token"], name: "index_organization_memberships_on_invitation_token", unique: true
    t.index ["user_id", "organization_id"], name: "index_organization_memberships_on_user_id_and_organization_id", unique: true
  end

  create_table "organizations", force: :cascade do |t|
    t.integer "articles_count", default: 0, null: false
    t.integer "baseline_score", default: 0
    t.string "bg_color_hex"
    t.string "company_size"
    t.string "cover_image"
    t.datetime "created_at", precision: nil, null: false
    t.integer "credits_count", default: 0, null: false
    t.text "cta_body_markdown"
    t.string "cta_button_text"
    t.string "cta_button_url"
    t.text "cta_processed_html"
    t.boolean "currently_paused_promotional_billboards", default: false, null: false
    t.string "custom_domain"
    t.string "directory_categories", default: [], null: false, array: true
    t.boolean "directory_featured"
    t.string "directory_intro"
    t.integer "directory_priority", default: 0, null: false
    t.string "email"
    t.boolean "fully_trusted", default: false, null: false
    t.string "github_username"
    t.jsonb "header_cta", default: {}, null: false
    t.integer "ideal_daily_promoted_billboard_impressions", default: 0, null: false
    t.datetime "last_article_at", precision: nil, default: "2017-01-01 05:00:00"
    t.datetime "latest_article_updated_at", precision: nil
    t.string "location"
    t.string "name"
    t.string "old_old_slug"
    t.string "old_slug"
    t.integer "past_24_hours_promoted_billboard_impressions", default: 0, null: false
    t.string "profile_image"
    t.datetime "profile_updated_at", precision: nil, default: "2017-01-01 05:00:00"
    t.text "proof"
    t.boolean "related_cards_hidden", default: false, null: false
    t.string "related_tag_names", default: [], null: false, array: true
    t.string "secret"
    t.string "slug"
    t.string "social_image"
    t.jsonb "social_links", default: {}, null: false
    t.integer "spent_credits_count", default: 0, null: false
    t.string "story"
    t.text "summary"
    t.string "tag_line"
    t.string "tech_stack"
    t.string "text_color_hex"
    t.integer "tls_status", default: 0, null: false
    t.string "tls_subscription_id"
    t.string "twitter_username"
    t.integer "unspent_credits_count", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "url"
    t.string "verification_error"
    t.string "verification_status"
    t.string "verification_url"
    t.boolean "verified", default: false, null: false
    t.datetime "verified_at"
    t.index "directory_priority DESC, lower((name)::text), id", name: "index_organizations_on_directory_order"
    t.index ["currently_paused_promotional_billboards"], name: "idx_orgs_on_currently_paused_promo_billboards"
    t.index ["custom_domain"], name: "index_organizations_on_custom_domain", unique: true, where: "((custom_domain IS NOT NULL) AND ((custom_domain)::text <> ''::text))"
    t.index ["directory_categories"], name: "index_organizations_on_directory_categories", using: :gin
    t.index ["ideal_daily_promoted_billboard_impressions"], name: "idx_orgs_on_ideal_daily_promoted_bb_impressions"
    t.index ["old_old_slug"], name: "index_organizations_on_old_old_slug"
    t.index ["old_slug"], name: "index_organizations_on_old_slug"
    t.index ["related_tag_names"], name: "index_organizations_on_related_tag_names", using: :gin
    t.index ["secret"], name: "index_organizations_on_secret", unique: true
    t.index ["slug"], name: "index_organizations_on_slug", unique: true
    t.index ["tls_subscription_id"], name: "index_organizations_on_tls_subscription_id", unique: true, where: "((tls_subscription_id IS NOT NULL) AND ((tls_subscription_id)::text <> ''::text))"
  end

  create_table "page_templates", force: :cascade do |t|
    t.text "body_html"
    t.text "body_markdown"
    t.datetime "created_at", null: false
    t.jsonb "data_schema", default: {}, null: false
    t.text "description"
    t.bigint "forked_from_id"
    t.string "name", null: false
    t.string "template_type", default: "contained"
    t.datetime "updated_at", null: false
    t.index ["forked_from_id"], name: "index_page_templates_on_forked_from_id"
    t.index ["name"], name: "index_page_templates_on_name", unique: true
  end

  create_table "page_views", force: :cascade do |t|
    t.bigint "article_id"
    t.integer "counts_for_number_of_views", default: 1
    t.datetime "created_at", precision: nil, null: false
    t.string "domain"
    t.string "path"
    t.string "referrer"
    t.string "region"
    t.integer "time_tracked_in_seconds", default: 15
    t.datetime "updated_at", precision: nil, null: false
    t.string "user_agent"
    t.bigint "user_id"
    t.bigint "viewable_id"
    t.string "viewable_type"
    t.index ["article_id", "created_at"], name: "index_page_views_on_article_id_and_created_at"
    t.index ["article_id"], name: "index_page_views_on_article_id"
    t.index ["created_at"], name: "index_page_views_on_created_at"
    t.index ["user_id"], name: "index_page_views_on_user_id"
    t.index ["viewable_type", "viewable_id"], name: "index_page_views_on_viewable_type_and_viewable_id"
  end

  create_table "pages", force: :cascade do |t|
    t.text "body_css"
    t.text "body_html"
    t.jsonb "body_json"
    t.text "body_markdown"
    t.datetime "created_at", precision: nil, null: false
    t.string "description"
    t.bigint "event_id"
    t.boolean "is_top_level_path", default: false
    t.boolean "landing_page", default: false, null: false
    t.bigint "organization_id"
    t.bigint "page_template_id"
    t.integer "position", default: 0, null: false
    t.text "processed_html"
    t.string "redirect_to_url"
    t.boolean "show_in_navigation", default: true, null: false
    t.string "slug"
    t.string "social_image"
    t.bigint "subforem_id"
    t.string "template"
    t.jsonb "template_data", default: {}
    t.string "title"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["event_id"], name: "index_pages_on_event_id"
    t.index ["organization_id"], name: "index_pages_on_organization_id"
    t.index ["page_template_id"], name: "index_pages_on_page_template_id"
    t.index ["slug", "subforem_id"], name: "index_pages_on_slug_and_subforem_id", unique: true
    t.index ["subforem_id"], name: "index_pages_on_subforem_id"
    t.index ["user_id"], name: "index_pages_on_user_id"
  end

  create_table "pghero_query_stats", force: :cascade do |t|
    t.bigint "calls"
    t.datetime "captured_at", precision: nil
    t.text "database"
    t.text "query"
    t.bigint "query_hash"
    t.float "total_time"
    t.text "user"
    t.index ["database", "captured_at"], name: "index_pghero_query_stats_on_database_and_captured_at"
  end

  create_table "podcast_episode_appearances", force: :cascade do |t|
    t.boolean "approved", default: false, null: false
    t.datetime "created_at", null: false
    t.boolean "featured_on_user_profile", default: false, null: false
    t.bigint "podcast_episode_id", null: false
    t.string "role", default: "guest", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["podcast_episode_id", "user_id"], name: "index_pod_episode_appearances_on_podcast_episode_id_and_user_id", unique: true
  end

  create_table "podcast_episodes", force: :cascade do |t|
    t.boolean "any_comments_hidden", default: false
    t.text "body"
    t.integer "comments_count", default: 0, null: false
    t.datetime "created_at", precision: nil, null: false
    t.string "guid", null: false
    t.boolean "https", default: true
    t.string "image"
    t.string "itunes_url"
    t.string "media_url", null: false
    t.bigint "podcast_id"
    t.text "processed_html"
    t.datetime "published_at", precision: nil
    t.text "quote"
    t.boolean "reachable", default: true
    t.integer "reactions_count", default: 0, null: false
    t.string "slug", null: false
    t.string "social_image"
    t.string "status_notice"
    t.string "subtitle"
    t.text "summary"
    t.string "title", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "website_url"
    t.index "(((to_tsvector('simple'::regconfig, COALESCE(body, ''::text)) || to_tsvector('simple'::regconfig, COALESCE((subtitle)::text, ''::text))) || to_tsvector('simple'::regconfig, COALESCE((title)::text, ''::text))))", name: "index_podcast_episodes_on_search_fields_as_tsvector", using: :gin
    t.index ["guid"], name: "index_podcast_episodes_on_guid", unique: true
    t.index ["media_url"], name: "index_podcast_episodes_on_media_url", unique: true
    t.index ["podcast_id"], name: "index_podcast_episodes_on_podcast_id"
    t.index ["published_at"], name: "index_podcast_episodes_on_published_at", order: :desc
    t.index ["title"], name: "index_podcast_episodes_on_title"
    t.index ["website_url"], name: "index_podcast_episodes_on_website_url"
  end

  create_table "podcast_ownerships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "podcast_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["podcast_id", "user_id"], name: "index_podcast_ownerships_on_podcast_id_and_user_id", unique: true
  end

  create_table "podcasts", force: :cascade do |t|
    t.string "android_url"
    t.datetime "created_at", precision: nil, null: false
    t.bigint "creator_id"
    t.text "description"
    t.boolean "featured", default: false
    t.string "feed_url", null: false
    t.string "image", null: false
    t.string "itunes_url"
    t.string "main_color_hex", null: false
    t.string "overcast_url"
    t.string "pattern_image"
    t.boolean "published", default: false
    t.boolean "reachable", default: true
    t.string "slug", null: false
    t.string "soundcloud_url"
    t.text "status_notice", default: ""
    t.string "title", null: false
    t.string "twitter_username"
    t.boolean "unique_website_url?", default: true
    t.datetime "updated_at", precision: nil, null: false
    t.string "website_url"
    t.index ["creator_id"], name: "index_podcasts_on_creator_id"
    t.index ["feed_url"], name: "index_podcasts_on_feed_url", unique: true
    t.index ["published"], name: "index_podcasts_on_published", where: "(published = true)"
    t.index ["reachable"], name: "index_podcasts_on_reachable", where: "(reachable = true)"
    t.index ["slug"], name: "index_podcasts_on_slug", unique: true
  end

  create_table "poll_options", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.string "markdown"
    t.bigint "poll_id"
    t.integer "poll_votes_count", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.string "processed_html"
    t.string "supplementary_text"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["poll_id", "position"], name: "index_poll_options_on_poll_id_and_position"
  end

  create_table "poll_skips", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "poll_id"
    t.integer "session_start", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["poll_id", "user_id"], name: "index_poll_skips_on_poll_and_user", unique: true
    t.index ["user_id", "poll_id", "session_start"], name: "index_poll_skips_on_user_poll_session"
  end

  create_table "poll_text_responses", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "poll_id", null: false
    t.integer "session_start", default: 0, null: false
    t.text "text_content"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["poll_id", "user_id", "session_start"], name: "index_poll_text_responses_on_poll_user_session_unique", unique: true
    t.index ["poll_id"], name: "index_poll_text_responses_on_poll_id"
    t.index ["user_id", "poll_id", "session_start"], name: "index_poll_text_responses_on_user_poll_session"
    t.index ["user_id"], name: "index_poll_text_responses_on_user_id"
  end

  create_table "poll_votes", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "poll_id", null: false
    t.bigint "poll_option_id", null: false
    t.integer "session_start", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id", null: false
    t.index ["poll_id", "user_id"], name: "index_poll_votes_on_poll_user_regular", where: "(session_start = 0)"
    t.index ["poll_option_id", "user_id", "session_start"], name: "index_poll_votes_on_poll_option_user_session_unique", unique: true
    t.index ["poll_option_id", "user_id"], name: "index_poll_votes_on_poll_option_user_regular", where: "(session_start = 0)"
    t.index ["user_id", "poll_id", "session_start"], name: "index_poll_votes_on_user_poll_session"
  end

  create_table "polls", force: :cascade do |t|
    t.bigint "article_id"
    t.datetime "created_at", precision: nil, null: false
    t.integer "poll_options_count", default: 0, null: false
    t.integer "poll_skips_count", default: 0, null: false
    t.integer "poll_votes_count", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.string "prompt_html"
    t.string "prompt_markdown"
    t.integer "scale_max"
    t.integer "scale_min"
    t.bigint "survey_id"
    t.integer "type_of", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_id", "position"], name: "index_polls_on_survey_id_and_position"
    t.index ["survey_id"], name: "index_polls_on_survey_id"
    t.index ["type_of"], name: "index_polls_on_type_of"
  end

  create_table "profile_drafts", force: :cascade do |t|
    t.bigint "article_id"
    t.string "cover", default: "city", null: false
    t.datetime "created_at", null: false
    t.text "intro"
    t.string "invitation"
    t.string "milestone"
    t.string "sections", default: ["lid", "first", "article"], null: false, array: true
    t.string "stickers", default: [], null: false, array: true
    t.text "story"
    t.string "theme", default: "scrapbook", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["article_id"], name: "index_profile_drafts_on_article_id"
    t.index ["user_id"], name: "index_profile_drafts_on_user_id", unique: true
  end

  create_table "profile_field_groups", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "description"
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_profile_field_groups_on_name", unique: true
  end

  create_table "profile_fields", force: :cascade do |t|
    t.string "attribute_name", null: false
    t.datetime "created_at", null: false
    t.string "description"
    t.integer "display_area", default: 1, null: false
    t.integer "input_type", default: 0, null: false
    t.citext "label", null: false
    t.string "placeholder_text"
    t.bigint "profile_field_group_id"
    t.boolean "show_in_onboarding", default: false, null: false
    t.datetime "updated_at", null: false
    t.index ["label"], name: "index_profile_fields_on_label", unique: true
    t.index ["profile_field_group_id"], name: "index_profile_fields_on_profile_field_group_id"
  end

  create_table "profile_pins", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "pinnable_id"
    t.string "pinnable_type"
    t.bigint "profile_id"
    t.string "profile_type"
    t.datetime "updated_at", precision: nil, null: false
    t.index ["pinnable_id", "profile_id", "profile_type", "pinnable_type"], name: "idx_pins_on_pinnable_id_profile_id_profile_type_pinnable_type", unique: true
    t.index ["profile_id"], name: "index_profile_pins_on_profile_id"
  end

  create_table "profiles", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}, null: false
    t.string "location"
    t.text "summary"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "website_url"
    t.index ["user_id"], name: "index_profiles_on_user_id", unique: true
  end

  create_table "rating_votes", force: :cascade do |t|
    t.bigint "article_id"
    t.string "context", default: "explicit"
    t.datetime "created_at", precision: nil, null: false
    t.string "group"
    t.float "rating"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["article_id"], name: "index_rating_votes_on_article_id"
    t.index ["user_id", "article_id", "context"], name: "index_rating_votes_on_user_id_and_article_id_and_context", unique: true
  end

  create_table "reactions", force: :cascade do |t|
    t.string "category"
    t.datetime "created_at", precision: nil, null: false
    t.float "points", default: 1.0
    t.bigint "reactable_id"
    t.string "reactable_type"
    t.string "status", default: "valid"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["category"], name: "index_reactions_on_category"
    t.index ["created_at"], name: "index_reactions_on_created_at"
    t.index ["points"], name: "index_reactions_on_points"
    t.index ["reactable_id", "reactable_type", "created_at"], name: "index_reactions_on_reactable_and_created_at"
    t.index ["reactable_id", "reactable_type"], name: "index_reactions_on_reactable_id_and_reactable_type"
    t.index ["reactable_id", "reactable_type", "category"], name: "index_reactions_on_reactable_id_type_and_category"
    t.index ["reactable_type"], name: "index_reactions_on_reactable_type"
    t.index ["status"], name: "index_reactions_on_status"
    t.index ["user_id", "created_at"], name: "index_reactions_on_user_id_created_at_for_readinglist", order: { created_at: :desc }, where: "((category)::text = 'readinglist'::text)"
    t.index ["user_id", "reactable_id", "reactable_type", "category"], name: "index_reactions_on_user_id_reactable_id_reactable_type_category", unique: true
  end

  create_table "recommended_articles_lists", force: :cascade do |t|
    t.integer "article_ids", default: [], array: true
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.string "name"
    t.integer "placement_area", default: 0
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["article_ids"], name: "index_recommended_articles_lists_on_article_ids", using: :gin
    t.index ["expires_at"], name: "index_recommended_articles_lists_on_expires_at"
    t.index ["placement_area"], name: "index_recommended_articles_lists_on_placement_area"
    t.index ["user_id", "expires_at"], name: "index_recommended_articles_lists_on_user_and_expires"
    t.index ["user_id"], name: "index_recommended_articles_lists_on_user_id"
  end

  create_table "request_redirects", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "destination_url", null: false
    t.string "original_url", null: false
    t.string "request_domain", null: false
    t.datetime "updated_at", null: false
    t.index ["request_domain", "original_url"], name: "index_request_redirects_on_request_domain_and_original_url", unique: true
  end

  create_table "response_templates", force: :cascade do |t|
    t.text "content", null: false
    t.string "content_type", null: false
    t.datetime "created_at", precision: nil, null: false
    t.string "title", null: false
    t.string "type_of", null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["content", "user_id", "type_of", "content_type"], name: "idx_response_templates_on_content_user_id_type_of_content_type", unique: true
    t.index ["type_of"], name: "index_response_templates_on_type_of"
    t.index ["user_id", "type_of"], name: "index_response_templates_on_user_id_and_type_of"
  end

  create_table "roles", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.string "name"
    t.bigint "resource_id"
    t.string "resource_type"
    t.datetime "updated_at", precision: nil
    t.index ["name", "resource_type", "resource_id"], name: "index_roles_on_name_and_resource_type_and_resource_id"
    t.index ["name"], name: "index_roles_on_name"
  end

  create_table "scheduled_automations", force: :cascade do |t|
    t.string "action", null: false
    t.jsonb "action_config", default: {}
    t.text "additional_instructions"
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.string "frequency", null: false
    t.jsonb "frequency_config", default: {}
    t.datetime "last_run_at"
    t.datetime "next_run_at"
    t.string "service_name", null: false
    t.string "state", default: "active", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["next_run_at"], name: "index_scheduled_automations_on_next_run_at"
    t.index ["state", "next_run_at"], name: "index_scheduled_automations_on_state_and_next_run_at"
    t.index ["user_id", "enabled"], name: "index_scheduled_automations_on_user_id_and_enabled"
    t.index ["user_id"], name: "index_scheduled_automations_on_user_id"
  end

  create_table "segmented_users", force: :cascade do |t|
    t.bigint "audience_segment_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["audience_segment_id", "user_id"], name: "index_segmented_users_on_audience_segment_and_user", unique: true
    t.index ["audience_segment_id"], name: "index_segmented_users_on_audience_segment_id"
    t.index ["user_id"], name: "index_segmented_users_on_user_id"
  end

  create_table "settings_ai_functions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_ai_functions_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_ai_functions_on_var_and_subforem_id", unique: true
  end

  create_table "settings_authentications", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_authentications_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_authentications_on_var_and_subforem_id", unique: true
  end

  create_table "settings_campaigns", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_campaigns_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_campaigns_on_var_and_subforem_id", unique: true
  end

  create_table "settings_communities", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_communities_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_communities_on_var_and_subforem_id", unique: true
  end

  create_table "settings_rate_limits", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_rate_limits_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_rate_limits_on_var_and_subforem_id", unique: true
  end

  create_table "settings_smtp", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_smtp_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_smtp_on_var_and_subforem_id", unique: true
  end

  create_table "settings_user_experiences", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_settings_user_experiences_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_settings_user_experiences_on_var_and_subforem_id", unique: true
  end

  create_table "site_configs", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.bigint "subforem_id"
    t.datetime "updated_at", precision: nil, null: false
    t.text "value"
    t.string "var", null: false
    t.index ["subforem_id"], name: "index_site_configs_on_subforem_id"
    t.index ["var", "subforem_id"], name: "index_site_configs_on_var_and_subforem_id", unique: true
  end

  create_table "subforems", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "discoverable", default: false, null: false
    t.string "domain", null: false
    t.integer "hotness_score", default: 0, null: false
    t.boolean "misc", default: false, null: false
    t.boolean "root", default: false
    t.integer "score", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_subforems_on_domain", unique: true
    t.index ["hotness_score"], name: "index_subforems_on_hotness_score"
    t.index ["misc"], name: "index_subforems_on_misc"
    t.index ["score"], name: "index_subforems_on_score"
  end

  create_table "survey_completions", force: :cascade do |t|
    t.bigint "billboard_id"
    t.datetime "completed_at", null: false
    t.datetime "created_at", null: false
    t.bigint "survey_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["billboard_id"], name: "index_survey_completions_on_billboard_id", where: "(billboard_id IS NOT NULL)"
    t.index ["survey_id"], name: "idx_survey_completions_survey"
    t.index ["survey_id"], name: "index_survey_completions_on_survey_id"
    t.index ["user_id", "survey_id"], name: "idx_survey_completions_user_survey", unique: true
    t.index ["user_id"], name: "idx_survey_completions_user"
    t.index ["user_id"], name: "index_survey_completions_on_user_id"
  end

  create_table "surveys", force: :cascade do |t|
    t.boolean "active", default: true
    t.boolean "allow_resubmission", default: false, null: false
    t.datetime "created_at", null: false
    t.integer "daily_email_distributions", default: 0
    t.boolean "display_title", default: true
    t.boolean "draft", default: false, null: false
    t.bigint "draft_author_id"
    t.integer "emails_sent_count", default: 0, null: false
    t.text "extra_email_context_paragraph"
    t.string "old_old_slug"
    t.string "old_slug"
    t.datetime "sending_started_at"
    t.string "slug"
    t.datetime "target_completion_date"
    t.integer "target_response_count", default: 0, null: false
    t.string "title", null: false
    t.integer "type_of", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["old_old_slug"], name: "index_surveys_on_old_old_slug"
    t.index ["old_slug"], name: "index_surveys_on_old_slug"
    t.index ["slug"], name: "index_surveys_on_slug", unique: true
  end

  create_table "tag_adjustments", force: :cascade do |t|
    t.string "adjustment_type"
    t.bigint "article_id"
    t.datetime "created_at", precision: nil, null: false
    t.string "reason_for_adjustment"
    t.string "status"
    t.bigint "tag_id"
    t.string "tag_name"
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "user_id"
    t.index ["article_id"], name: "index_tag_adjustments_on_article_id"
  end

  create_table "tag_subforem_relationships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "subforem_id", null: false
    t.boolean "supported", default: true
    t.bigint "tag_id", null: false
    t.datetime "updated_at", null: false
    t.index ["subforem_id"], name: "index_tag_subforem_relationships_on_subforem_id"
    t.index ["tag_id"], name: "index_tag_subforem_relationships_on_tag_id"
  end

  create_table "taggings", force: :cascade do |t|
    t.string "context", limit: 128
    t.datetime "created_at", precision: nil
    t.bigint "tag_id"
    t.bigint "taggable_id"
    t.string "taggable_type"
    t.bigint "tagger_id"
    t.string "tagger_type"
    t.index ["context"], name: "index_taggings_on_context"
    t.index ["tag_id", "taggable_id", "taggable_type", "context", "tagger_id", "tagger_type"], name: "taggings_idx", unique: true
    t.index ["tag_id"], name: "index_taggings_on_tag_id"
    t.index ["taggable_id", "taggable_type", "context"], name: "index_taggings_on_taggable_id_and_taggable_type_and_context"
    t.index ["taggable_id", "taggable_type", "tagger_id", "context"], name: "taggings_idy"
    t.index ["taggable_id"], name: "index_taggings_on_taggable_id"
    t.index ["taggable_type"], name: "index_taggings_on_taggable_type"
    t.index ["tagger_id", "tagger_type"], name: "index_taggings_on_tagger_id_and_tagger_type"
    t.index ["tagger_id"], name: "index_taggings_on_tagger_id"
  end

  create_table "tags", force: :cascade do |t|
    t.jsonb "additional_questions", default: [], null: false
    t.string "alias_for"
    t.bigint "badge_id"
    t.string "bg_color_hex"
    t.string "category", default: "uncategorized", null: false
    t.text "context_note_instructions"
    t.datetime "created_at", precision: nil, null: false
    t.integer "hotness_score", default: 0
    t.string "keywords_for_search"
    t.text "moderation_instructions"
    t.string "name"
    t.string "pretty_name"
    t.string "profile_image"
    t.boolean "requires_approval", default: false
    t.text "rules_html"
    t.text "rules_markdown"
    t.string "short_summary"
    t.string "social_image"
    t.string "social_preview_template", default: "article"
    t.text "submission_template"
    t.boolean "suggested", default: false
    t.boolean "supported", default: false
    t.integer "taggings_count", default: 0
    t.string "text_color_hex"
    t.datetime "updated_at", precision: nil, null: false
    t.text "wiki_body_html"
    t.text "wiki_body_markdown"
    t.index ["hotness_score"], name: "index_tags_on_hotness_score"
    t.index ["name"], name: "index_tags_on_name", unique: true
    t.index ["social_preview_template"], name: "index_tags_on_social_preview_template"
    t.index ["supported"], name: "index_tags_on_supported"
    t.index ["taggings_count"], name: "index_tags_on_taggings_count"
  end

  create_table "trend_memberships", force: :cascade do |t|
    t.bigint "article_id", null: false
    t.datetime "created_at", null: false
    t.float "distance", null: false
    t.bigint "trend_id", null: false
    t.datetime "updated_at", null: false
    t.index ["article_id"], name: "index_trend_memberships_on_article_id"
    t.index ["trend_id", "article_id"], name: "index_trend_memberships_uniqueness", unique: true
  end

  create_table "trends", force: :cascade do |t|
    t.integer "articles_count", default: 0, null: false
    t.vector "centroid_embedding", limit: 768, null: false
    t.string "cover_image"
    t.datetime "created_at", null: false
    t.text "description"
    t.datetime "first_observed_at", null: false
    t.text "key_questions", default: [], array: true
    t.datetime "last_observed_at", null: false
    t.string "name", null: false
    t.float "score", default: 0.0, null: false
    t.string "slug", null: false
    t.bigint "tag_id"
    t.datetime "updated_at", null: false
    t.index ["centroid_embedding"], name: "index_trends_on_centroid_embedding", opclass: :vector_cosine_ops, using: :hnsw
    t.index ["slug"], name: "index_trends_on_slug", unique: true
    t.index ["tag_id"], name: "index_trends_on_tag_id"
  end

  create_table "tweets", force: :cascade do |t|
    t.datetime "created_at", precision: nil, null: false
    t.text "extended_entities_serialized", default: "--- {}\n"
    t.integer "favorite_count"
    t.text "full_fetched_object_serialized", default: "--- {}\n"
    t.string "hashtags_serialized", default: "--- []\n"
    t.string "in_reply_to_status_id_code"
    t.string "in_reply_to_user_id_code"
    t.string "in_reply_to_username"
    t.boolean "is_quote_status"
    t.datetime "last_fetched_at", precision: nil
    t.text "media_serialized", default: "--- []\n"
    t.string "mentioned_usernames_serialized", default: "--- []\n"
    t.string "profile_image"
    t.string "quoted_tweet_id_code"
    t.integer "retweet_count"
    t.string "source"
    t.string "text"
    t.datetime "tweeted_at", precision: nil
    t.string "twitter_id_code"
    t.string "twitter_name"
    t.string "twitter_uid"
    t.integer "twitter_user_followers_count"
    t.integer "twitter_user_following_count"
    t.string "twitter_username"
    t.datetime "updated_at", precision: nil, null: false
    t.text "urls_serialized", default: "--- []\n"
    t.bigint "user_id"
    t.boolean "user_is_verified"
  end

  create_table "user_activities", force: :cascade do |t|
    t.jsonb "alltime_labels", default: []
    t.jsonb "alltime_organizations", default: []
    t.jsonb "alltime_reading_list_articles", default: []
    t.jsonb "alltime_subforems", default: []
    t.jsonb "alltime_tags", default: []
    t.jsonb "alltime_users", default: []
    t.datetime "created_at", null: false
    t.vector "interest_embedding", limit: 768
    t.datetime "last_activity_at"
    t.jsonb "recent_labels", default: []
    t.jsonb "recent_organizations", default: []
    t.jsonb "recent_subforems", default: []
    t.jsonb "recent_tags", default: []
    t.jsonb "recent_users", default: []
    t.jsonb "recently_viewed_articles", default: []
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["interest_embedding"], name: "index_user_activities_on_interest_embedding", opclass: :vector_cosine_ops, using: :hnsw
    t.index ["user_id"], name: "index_user_activities_on_user_id"
  end

  create_table "user_blocks", force: :cascade do |t|
    t.bigint "blocked_id", null: false
    t.bigint "blocker_id", null: false
    t.string "config", default: "default", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["blocked_id", "blocker_id"], name: "index_user_blocks_on_blocked_id_and_blocker_id", unique: true
    t.index ["blocker_id", "blocked_id"], name: "index_user_blocks_on_blocker_id_and_blocked_id"
  end

  create_table "user_languages", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "language", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_user_languages_on_user_id"
  end

  create_table "user_queries", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id", null: false
    t.text "description"
    t.integer "execution_count", default: 0, null: false
    t.datetime "last_executed_at"
    t.integer "max_execution_time_ms", default: 30000, null: false
    t.string "name", null: false
    t.text "query", null: false
    t.datetime "updated_at", null: false
    t.text "variable_definitions"
    t.text "variables"
    t.index ["active"], name: "index_user_queries_on_active"
    t.index ["created_by_id"], name: "index_user_queries_on_created_by_id"
    t.index ["last_executed_at"], name: "index_user_queries_on_last_executed_at"
    t.index ["name"], name: "index_user_queries_on_name", unique: true
  end

  create_table "user_subscriptions", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.datetime "created_at", null: false
    t.string "subscriber_email", null: false
    t.bigint "subscriber_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_subscription_sourceable_id"
    t.string "user_subscription_sourceable_type"
    t.index ["author_id"], name: "index_user_subscriptions_on_author_id"
    t.index ["subscriber_email"], name: "index_user_subscriptions_on_subscriber_email"
    t.index ["subscriber_id", "subscriber_email", "user_subscription_sourceable_type", "user_subscription_sourceable_id"], name: "index_subscriber_id_and_email_with_user_subscription_source", unique: true
    t.index ["user_subscription_sourceable_type", "user_subscription_sourceable_id"], name: "index_on_user_subscription_sourcebable_type_and_id"
  end

  create_table "user_visit_contexts", force: :cascade do |t|
    t.text "accept_language"
    t.datetime "created_at", null: false
    t.string "geolocation"
    t.datetime "last_visit_at"
    t.datetime "updated_at", null: false
    t.text "user_agent"
    t.bigint "user_id", null: false
    t.bigint "visit_count", default: 0
    t.index ["geolocation", "user_agent", "accept_language", "user_id"], name: "index_user_visit_contexts_on_all_attributes", unique: true
    t.index ["user_id"], name: "index_user_visit_contexts_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.integer "agent_sessions_count", default: 0, null: false
    t.string "apple_username"
    t.integer "articles_count", default: 0, null: false
    t.integer "badge_achievements_count", default: 0, null: false
    t.boolean "base_email_eligible", default: false, null: false
    t.bigint "blocked_by_count", default: 0, null: false
    t.bigint "blocking_others_count", default: 0, null: false
    t.boolean "checked_code_of_conduct", default: false
    t.boolean "checked_terms_and_conditions", default: false
    t.integer "comments_count", default: 0, null: false
    t.datetime "confirmation_sent_at", precision: nil
    t.string "confirmation_token"
    t.datetime "confirmed_at", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.integer "credits_count", default: 0, null: false
    t.datetime "current_sign_in_at", precision: nil
    t.inet "current_sign_in_ip"
    t.integer "current_subscriber_status", default: 0, null: false
    t.integer "earned_favorites_count", default: 0, null: false
    t.string "email"
    t.string "encrypted_password", default: "", null: false
    t.boolean "export_requested", default: false
    t.datetime "exported_at", precision: nil
    t.string "facebook_username"
    t.integer "failed_attempts", default: 0
    t.datetime "feed_fetched_at", precision: nil, default: "2017-01-01 05:00:00"
    t.integer "following_orgs_count", default: 0, null: false
    t.integer "following_tags_count", default: 0, null: false
    t.integer "following_users_count", default: 0, null: false
    t.string "forem_username"
    t.datetime "github_repos_updated_at", precision: nil, default: "2017-01-01 05:00:00"
    t.string "github_username"
    t.datetime "google_oauth2_created_at", precision: nil
    t.string "google_oauth2_username"
    t.datetime "invitation_accepted_at", precision: nil
    t.datetime "invitation_created_at", precision: nil
    t.integer "invitation_limit"
    t.datetime "invitation_sent_at", precision: nil
    t.string "invitation_token"
    t.integer "invitations_count", default: 0
    t.bigint "invited_by_id"
    t.string "invited_by_type"
    t.datetime "last_article_at", precision: nil, default: "2017-01-01 05:00:00"
    t.datetime "last_comment_at", precision: nil, default: "2017-01-01 05:00:00"
    t.datetime "last_followed_at", precision: nil
    t.datetime "last_moderation_notification", precision: nil, default: "2017-01-01 05:00:00"
    t.datetime "last_notification_activity", precision: nil
    t.string "last_onboarding_page"
    t.datetime "last_presence_at"
    t.datetime "last_reacted_at", precision: nil
    t.datetime "last_sign_in_at", precision: nil
    t.inet "last_sign_in_ip"
    t.datetime "latest_article_updated_at", precision: nil
    t.datetime "locked_at", precision: nil
    t.integer "max_score", default: 0
    t.string "mlh_username"
    t.string "name"
    t.string "old_old_username"
    t.string "old_username"
    t.boolean "onboarding_package_requested", default: false
    t.integer "onboarding_subforem_id"
    t.datetime "organization_info_updated_at", precision: nil
    t.string "payment_pointer"
    t.string "profile_image"
    t.datetime "profile_updated_at", precision: nil, default: "2017-01-01 05:00:00"
    t.integer "rating_votes_count", default: 0, null: false
    t.integer "reactions_count", default: 0, null: false
    t.boolean "registered", default: true
    t.datetime "registered_at", precision: nil
    t.datetime "remember_created_at", precision: nil
    t.string "remember_token"
    t.float "reputation_modifier", default: 1.0
    t.datetime "reset_password_sent_at", precision: nil
    t.string "reset_password_token"
    t.boolean "saw_onboarding", default: false
    t.integer "score", default: 0
    t.string "secret"
    t.integer "sign_in_count", default: 0, null: false
    t.string "sign_in_token"
    t.datetime "sign_in_token_sent_at"
    t.string "signup_cta_variant"
    t.integer "spent_credits_count", default: 0, null: false
    t.string "stripe_id_code"
    t.integer "subscribed_to_user_subscriptions_count", default: 0, null: false
    t.string "twitter_username"
    t.integer "type_of", default: 0, null: false
    t.string "unconfirmed_email"
    t.string "unlock_token"
    t.integer "unspent_credits_count", default: 0, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "username"
    t.index "to_tsvector('simple'::regconfig, COALESCE((name)::text, ''::text))", name: "index_users_on_name_as_tsvector", using: :gin
    t.index "to_tsvector('simple'::regconfig, COALESCE((username)::text, ''::text))", name: "index_users_on_username_as_tsvector", using: :gin
    t.index ["apple_username"], name: "index_users_on_apple_username"
    t.index ["badge_achievements_count"], name: "index_users_on_badge_achievements_count_leaderboard", where: "((registered = true) AND (score >= 0) AND (badge_achievements_count > 0))"
    t.index ["base_email_eligible"], name: "index_users_on_base_email_eligible", where: "(base_email_eligible = true)"
    t.index ["confirmation_token"], name: "index_users_on_confirmation_token", unique: true
    t.index ["created_at"], name: "index_users_on_created_at"
    t.index ["created_at"], name: "index_users_on_created_at_where_unregistered", order: :desc, where: "(registered = false)"
    t.index ["current_subscriber_status"], name: "index_users_on_current_subscriber_status"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["facebook_username"], name: "index_users_on_facebook_username"
    t.index ["feed_fetched_at"], name: "index_users_on_feed_fetched_at"
    t.index ["github_username"], name: "index_users_on_github_username", unique: true
    t.index ["google_oauth2_username"], name: "index_users_on_google_oauth2_username"
    t.index ["invitation_token"], name: "index_users_on_invitation_token", unique: true
    t.index ["invitations_count"], name: "index_users_on_invitations_count"
    t.index ["invited_by_id"], name: "index_users_on_invited_by_id"
    t.index ["invited_by_type", "invited_by_id"], name: "index_users_on_invited_by_type_and_invited_by_id"
    t.index ["mlh_username"], name: "index_users_on_mlh_username"
    t.index ["old_old_username"], name: "index_users_on_old_old_username"
    t.index ["old_username"], name: "index_users_on_old_username"
    t.index ["onboarding_subforem_id"], name: "index_users_on_onboarding_subforem_id"
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["score"], name: "index_users_on_score"
    t.index ["sign_in_token"], name: "index_users_on_sign_in_token", where: "(sign_in_token IS NOT NULL)"
    t.index ["twitter_username"], name: "index_users_on_twitter_username", unique: true
    t.index ["type_of"], name: "index_users_on_type_of"
    t.index ["unconfirmed_email"], name: "index_users_on_unconfirmed_email", where: "(unconfirmed_email IS NOT NULL)"
    t.index ["username"], name: "index_users_on_username", unique: true
    t.check_constraint "username IS NOT NULL", name: "users_username_not_null"
  end

  create_table "users_gdpr_delete_requests", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.string "name"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.string "username"
  end

  create_table "users_notification_settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "email_badge_notifications", default: true, null: false
    t.boolean "email_comment_notifications", default: true, null: false
    t.boolean "email_community_mod_newsletter", default: false, null: false
    t.boolean "email_digest_periodic", default: false, null: false
    t.boolean "email_follower_notifications", default: true, null: false
    t.boolean "email_membership_newsletter", default: false, null: false
    t.boolean "email_mention_notifications", default: true, null: false
    t.boolean "email_newsletter", default: false, null: false
    t.boolean "email_tag_mod_newsletter", default: false, null: false
    t.boolean "email_unread_notifications", default: true, null: false
    t.boolean "mobile_comment_notifications", default: true, null: false
    t.boolean "mobile_mention_notifications", default: true, null: false
    t.boolean "mod_roundrobin_notifications", default: true, null: false
    t.boolean "reaction_notifications", default: true, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.boolean "welcome_notifications", default: true, null: false
    t.index ["user_id"], name: "index_users_notification_settings_on_user_id", unique: true
  end

  create_table "users_roles", id: false, force: :cascade do |t|
    t.datetime "created_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.bigint "role_id"
    t.jsonb "sub_permissions"
    t.datetime "updated_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.bigint "user_id"
    t.index ["role_id"], name: "index_users_roles_on_role_id"
    t.index ["user_id", "role_id"], name: "index_users_roles_on_user_id_and_role_id"
  end

  create_table "users_settings", force: :cascade do |t|
    t.string "brand_color1", default: "#000000"
    t.integer "config_font", default: 0, null: false
    t.integer "config_homepage_feed", default: 0, null: false
    t.integer "config_navbar", default: 0, null: false
    t.integer "config_theme", default: 0, null: false
    t.integer "consecutive_feed_failures", default: 0, null: false
    t.text "content_preferences_input"
    t.datetime "content_preferences_updated_at"
    t.datetime "created_at", null: false
    t.boolean "disallow_subforem_reassignment", default: false, null: false
    t.boolean "display_announcements", default: true, null: false
    t.boolean "display_email_on_profile", default: false, null: false
    t.boolean "display_sponsors", default: true, null: false
    t.integer "editor_version", default: 0, null: false
    t.integer "experience_level"
    t.integer "feed_ai_preference", default: 0, null: false
    t.boolean "feed_mark_canonical", default: false, null: false
    t.boolean "feed_referential_link", default: true, null: false
    t.integer "feed_status", default: 0, null: false
    t.string "feed_status_message"
    t.string "feed_url"
    t.string "inbox_guidelines"
    t.integer "inbox_type", default: 0, null: false
    t.boolean "permit_adjacent_sponsors", default: true
    t.boolean "prefer_os_color_scheme", default: true
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["feed_url"], name: "index_users_settings_on_feed_url", where: "((COALESCE(feed_url, ''::character varying))::text <> ''::text)"
    t.index ["user_id"], name: "index_users_settings_on_user_id", unique: true
  end

  create_table "users_suspended_usernames", primary_key: "username_hash", id: :string, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "webpage_references", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "linked_domain_id", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.index ["linked_domain_id", "record_type", "record_id"], name: "idx_webpage_refs_on_domain_and_record"
    t.index ["linked_domain_id"], name: "index_webpage_references_on_linked_domain_id"
    t.index ["record_type", "record_id"], name: "index_webpage_references_on_record"
  end

  create_table "welcome_notifications", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  add_foreign_key "agent_page_reads", "articles", on_delete: :cascade
  add_foreign_key "agent_sessions", "users", on_delete: :cascade
  add_foreign_key "ahoy_events", "ahoy_visits", column: "visit_id", on_delete: :cascade
  add_foreign_key "ahoy_events", "users", on_delete: :cascade
  add_foreign_key "ahoy_messages", "feedback_messages", on_delete: :nullify
  add_foreign_key "ahoy_messages", "users", on_delete: :cascade
  add_foreign_key "ahoy_visits", "users", on_delete: :cascade
  add_foreign_key "ai_audits", "users", column: "affected_user_id"
  add_foreign_key "api_secrets", "users", on_delete: :cascade
  add_foreign_key "article_activities", "articles"
  add_foreign_key "article_notices", "articles", on_delete: :cascade
  add_foreign_key "article_organization_references", "articles", on_delete: :cascade
  add_foreign_key "article_organization_references", "organizations", on_delete: :cascade
  add_foreign_key "articles", "collections", on_delete: :nullify
  add_foreign_key "articles", "events", on_delete: :nullify
  add_foreign_key "articles", "organizations", on_delete: :nullify
  add_foreign_key "articles", "users", column: "favorited_by_user_id", on_delete: :nullify
  add_foreign_key "articles", "users", on_delete: :cascade
  add_foreign_key "audit_logs", "users"
  add_foreign_key "badge_achievements", "badges"
  add_foreign_key "badge_achievements", "users"
  add_foreign_key "badge_achievements", "users", column: "rewarder_id", on_delete: :nullify
  add_foreign_key "banished_users", "users", column: "banished_by_id", on_delete: :nullify
  add_foreign_key "billboard_campaigns", "organizations", on_delete: :nullify
  add_foreign_key "classified_listings", "classified_listing_categories"
  add_foreign_key "classified_listings", "organizations", on_delete: :cascade
  add_foreign_key "classified_listings", "users", on_delete: :cascade
  add_foreign_key "co_author_invitations", "articles", on_delete: :cascade
  add_foreign_key "co_author_invitations", "users", on_delete: :cascade
  add_foreign_key "collections", "organizations", on_delete: :nullify
  add_foreign_key "collections", "users", on_delete: :cascade
  add_foreign_key "comments", "users", column: "favorited_by_user_id", on_delete: :nullify
  add_foreign_key "comments", "users", on_delete: :cascade
  add_foreign_key "concept_accesses", "concepts", on_delete: :cascade
  add_foreign_key "concept_accesses", "users", on_delete: :cascade
  add_foreign_key "concept_daily_metrics", "concepts", on_delete: :cascade
  add_foreign_key "concept_memberships", "concepts", on_delete: :cascade
  add_foreign_key "context_notes", "articles"
  add_foreign_key "context_notes", "tags"
  add_foreign_key "credits", "organizations", on_delete: :restrict
  add_foreign_key "credits", "users", on_delete: :cascade
  add_foreign_key "devices", "consumer_apps"
  add_foreign_key "devices", "users"
  add_foreign_key "discussion_locks", "articles"
  add_foreign_key "discussion_locks", "users", column: "locking_user_id"
  add_foreign_key "display_ad_events", "display_ads", on_delete: :cascade
  add_foreign_key "display_ad_events", "users", on_delete: :cascade
  add_foreign_key "display_ads", "billboard_campaigns", on_delete: :nullify
  add_foreign_key "display_ads", "events"
  add_foreign_key "display_ads", "organizations", on_delete: :cascade
  add_foreign_key "email_authorizations", "users", on_delete: :cascade
  add_foreign_key "emails", "audience_segments"
  add_foreign_key "emails", "user_queries"
  add_foreign_key "event_memberships", "events", column: "child_event_id", on_delete: :cascade
  add_foreign_key "event_memberships", "events", column: "parent_event_id", on_delete: :cascade
  add_foreign_key "event_signups", "events"
  add_foreign_key "event_signups", "users"
  add_foreign_key "event_speakers", "events", on_delete: :cascade
  add_foreign_key "event_speakers", "users", on_delete: :nullify
  add_foreign_key "events", "organizations"
  add_foreign_key "events", "pages", on_delete: :restrict
  add_foreign_key "events", "users"
  add_foreign_key "feed_config_assignments", "feed_configs", on_delete: :nullify
  add_foreign_key "feed_config_assignments", "subforems", on_delete: :cascade
  add_foreign_key "feed_config_assignments", "users", on_delete: :cascade
  add_foreign_key "feed_events", "articles", on_delete: :cascade
  add_foreign_key "feed_events", "users", on_delete: :nullify
  add_foreign_key "feed_import_items", "articles", on_delete: :nullify
  add_foreign_key "feed_import_items", "feed_import_logs", on_delete: :cascade
  add_foreign_key "feed_import_logs", "feed_sources"
  add_foreign_key "feed_import_logs", "users", on_delete: :cascade
  add_foreign_key "feed_sources", "organizations", on_delete: :nullify
  add_foreign_key "feed_sources", "users", column: "author_user_id", on_delete: :nullify
  add_foreign_key "feed_sources", "users", on_delete: :cascade
  add_foreign_key "feedback_messages", "users", column: "affected_id", on_delete: :nullify
  add_foreign_key "feedback_messages", "users", column: "offender_id", on_delete: :nullify
  add_foreign_key "feedback_messages", "users", column: "reporter_id", on_delete: :nullify
  add_foreign_key "flag_appeals", "users", column: "resolved_by_id", on_delete: :nullify
  add_foreign_key "flag_appeals", "users", on_delete: :cascade
  add_foreign_key "github_repos", "users", on_delete: :cascade
  add_foreign_key "html_variants", "users", on_delete: :cascade
  add_foreign_key "identities", "users", on_delete: :cascade
  add_foreign_key "lead_submissions", "organization_lead_forms", on_delete: :cascade
  add_foreign_key "lead_submissions", "users", on_delete: :cascade
  add_foreign_key "mentions", "users", on_delete: :cascade
  add_foreign_key "notes", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "notification_subscriptions", "users", on_delete: :cascade
  add_foreign_key "notifications", "organizations", on_delete: :cascade
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "onboarding_checklists", "users", on_delete: :cascade
  add_foreign_key "organization_lead_forms", "organizations", on_delete: :cascade
  add_foreign_key "organization_memberships", "organizations", on_delete: :cascade
  add_foreign_key "organization_memberships", "users", on_delete: :cascade
  add_foreign_key "page_views", "articles", on_delete: :cascade
  add_foreign_key "page_views", "users", on_delete: :nullify
  add_foreign_key "pages", "events", on_delete: :cascade
  add_foreign_key "pages", "organizations", on_delete: :nullify
  add_foreign_key "pages", "users", on_delete: :cascade
  add_foreign_key "podcast_episode_appearances", "podcast_episodes"
  add_foreign_key "podcast_episode_appearances", "users"
  add_foreign_key "podcast_episodes", "podcasts", on_delete: :cascade
  add_foreign_key "podcast_ownerships", "podcasts"
  add_foreign_key "podcast_ownerships", "users"
  add_foreign_key "podcasts", "users", column: "creator_id"
  add_foreign_key "poll_options", "polls", on_delete: :cascade
  add_foreign_key "poll_skips", "polls", on_delete: :cascade
  add_foreign_key "poll_skips", "users", on_delete: :cascade
  add_foreign_key "poll_text_responses", "polls"
  add_foreign_key "poll_text_responses", "users"
  add_foreign_key "poll_votes", "poll_options", on_delete: :cascade
  add_foreign_key "poll_votes", "polls", on_delete: :cascade
  add_foreign_key "poll_votes", "users", on_delete: :cascade
  add_foreign_key "polls", "articles", on_delete: :cascade
  add_foreign_key "profile_drafts", "articles", on_delete: :nullify
  add_foreign_key "profile_drafts", "users", on_delete: :cascade
  add_foreign_key "profile_fields", "profile_field_groups"
  add_foreign_key "profiles", "users", on_delete: :cascade
  add_foreign_key "rating_votes", "articles", on_delete: :cascade
  add_foreign_key "rating_votes", "users", on_delete: :nullify
  add_foreign_key "reactions", "users", on_delete: :cascade
  add_foreign_key "recommended_articles_lists", "users"
  add_foreign_key "response_templates", "users"
  add_foreign_key "scheduled_automations", "users"
  add_foreign_key "segmented_users", "audience_segments"
  add_foreign_key "segmented_users", "users"
  add_foreign_key "survey_completions", "display_ads", column: "billboard_id", on_delete: :nullify, validate: false
  add_foreign_key "survey_completions", "surveys"
  add_foreign_key "survey_completions", "users"
  add_foreign_key "tag_adjustments", "articles", on_delete: :cascade
  add_foreign_key "tag_adjustments", "tags", on_delete: :cascade
  add_foreign_key "tag_adjustments", "users", on_delete: :cascade
  add_foreign_key "tag_subforem_relationships", "subforems"
  add_foreign_key "tag_subforem_relationships", "tags"
  add_foreign_key "taggings", "tags", on_delete: :cascade
  add_foreign_key "tags", "badges", on_delete: :nullify
  add_foreign_key "trend_memberships", "articles"
  add_foreign_key "trend_memberships", "trends"
  add_foreign_key "trends", "tags", on_delete: :nullify
  add_foreign_key "tweets", "users", on_delete: :nullify
  add_foreign_key "user_activities", "users"
  add_foreign_key "user_blocks", "users", column: "blocked_id"
  add_foreign_key "user_blocks", "users", column: "blocker_id"
  add_foreign_key "user_languages", "users"
  add_foreign_key "user_queries", "users", column: "created_by_id"
  add_foreign_key "user_subscriptions", "users", column: "author_id"
  add_foreign_key "user_subscriptions", "users", column: "subscriber_id"
  add_foreign_key "user_visit_contexts", "users"
  add_foreign_key "users_notification_settings", "users"
  add_foreign_key "users_roles", "roles", on_delete: :cascade
  add_foreign_key "users_roles", "users", on_delete: :cascade
  add_foreign_key "users_settings", "users"
  create_trigger("update_reading_list_document", :generated => true, :compatibility => 1).
      on("articles").
      name("update_reading_list_document").
      before(:insert, :update).
      for_each(:row).
      declare("l_org_vector tsvector; l_user_vector tsvector") do
    <<-SQL_ACTIONS
NEW.reading_list_document :=
  setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.title, ''))), 'A') ||
  setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.cached_tag_list, ''))), 'B') ||
  setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.body_markdown, ''))), 'C') ||
  setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.cached_user_name, ''))), 'D') ||
  setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.cached_user_username, ''))), 'D') ||
  setweight(to_tsvector('simple'::regconfig,
    unaccent(
      coalesce(
        array_to_string(
          -- cached_organization is serialized to the DB as a YAML string, we extract only the name attribute
          regexp_match(NEW.cached_organization, 'name: (.*)$', 'n'),
          ' '
        ),
        ''
      )
    )
  ), 'D');
    SQL_ACTIONS
  end

  create_trigger("count_added_audience_members", :compatibility => 0).
      on("segmented_users").
      after(:insert).
      for_each(:statement).
      new_as(:added) do
    <<-SQL_ACTIONS
UPDATE audience_segments AS segment
SET members_count = members_count + batch.size, membership_revision = membership_revision + 1
FROM (
  SELECT audience_segment_id, COUNT(*) AS size
  FROM added
  GROUP BY audience_segment_id
  ORDER BY audience_segment_id
) AS batch
WHERE segment.id = batch.audience_segment_id AND segment.review_state <> 0;
    SQL_ACTIONS
  end

  create_trigger("count_removed_audience_members", :compatibility => 0).
      on("segmented_users").
      after(:delete).
      for_each(:statement).
      old_as(:removed) do
    <<-SQL_ACTIONS
UPDATE audience_segments AS segment
SET members_count = members_count - batch.size, membership_revision = membership_revision + 1
FROM (
  SELECT audience_segment_id, COUNT(*) AS size
  FROM removed
  GROUP BY audience_segment_id
  ORDER BY audience_segment_id
) AS batch
WHERE segment.id = batch.audience_segment_id AND segment.review_state <> 0;
    SQL_ACTIONS
  end

end
