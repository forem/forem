# rubocop:disable Metrics/BlockLength

Rails.application.routes.draw do
  # Devise does not support scoping omniauth callbacks under a dynamic segment
  # so this lives outside our i18n scope.
  devise_for :users, controllers: {
    omniauth_callbacks: "omniauth_callbacks",
    registrations: "registrations",
    invitations: "invitations",
    passwords: "passwords",
    sessions: "sessions",
    confirmations: "confirmations"
  }

  devise_scope :user do
    get "/enter", to: "registrations#new", as: :sign_up
    get "/users/password", to: redirect("/users/password/new")
    get "/confirm-email", to: "confirmations#new"
    delete "/sign_out", to: "devise/sessions#destroy"
    post "/users/auth/account_switch/confirm",
         to: "omniauth_callbacks#confirm_account_switch", as: :user_account_switch_confirm
    post "/users/auth/account_switch/cancel",
         to: "omniauth_callbacks#cancel_account_switch", as: :user_account_switch_cancel
  end

  # This route makes default Ahoy Email redirect URLs available to us
  # However, we monkeypatch this behavior in config/initializers/ahoy_email.rb so this
  # routes is not currently where emails pass through.
  mount AhoyEmail::Engine => "/ahoy"

  # Custom controller for tracking clicks asynchronously
  namespace :ahoy do
    post "email_clicks", to: "email_clicks#create"
  end

  get "/up", to: "rails/health#show", as: :rails_health_check
  get "/r/mobile", to: "deep_links#mobile"
  get "/.well-known/apple-app-site-association", to: "deep_links#aasa"
  get "/a/:code", to: "articles#short_link", as: :article_short, constraints: { code: /[0-9a-pA-P]+/ }

  constraints OrgCustomDomainConstraint.new do
    get "/index.content.md", to: "stories#custom_domain_show", format: false, defaults: { slug: "index", format: "md" }
    get "/index.md", to: "stories#custom_domain_index", format: false, defaults: { format: "md" }
    get "/", to: "stories#custom_domain_index"
    get "/feed", to: "articles#feed", as: nil, defaults: { format: "rss" }
    get "/rss", to: "articles#feed", as: nil, defaults: { format: "rss" }
    get "/p/:page_suffix", to: "stories#custom_domain_index", as: "custom_domain_organization_custom_page",
                           constraints: { format: /html|md/ }
    get "/:org_slug/:slug",
        to: "stories#custom_domain_show",
        constraints: {
          org_slug: %r{[^/.]+},
          slug: %r{[^/.]+}
        }
    get "/:slug",
        to: "stories#custom_domain_show",
        constraints: {
          slug: %r{[^/.]+}
        }
  end

  get "/index.md", to: "stories#index", format: false, defaults: { format: "md" }
  get "/index.content.md", to: "stories#index", format: false, defaults: { username: "index", format: "md" }

  # [@forem/delightful] - all routes are nested under this optional scope to
  # begin supporting i18n.
  scope "(/locale/:locale)", defaults: { locale: nil } do
    get "/locale/:locale", to: "stories#index"

    draw :admin

    # The lambda (e.g. `->`) allows for dynamic checking.  In other words we check with each
    # request.
    draw :listing

    namespace :stories, defaults: { format: "json" } do
      resource :feed, only: [:show] do
        resource :pinned_article, only: %w[show update destroy]

        get ":timeframe", to: "feeds#show", as: :timeframe
      end
    end

    namespace :api, defaults: { format: "json" } do
      scope module: :v1, constraints: ApiConstraints.new(version: 1, default: false) do
        # V1 only endpoints
        put "/articles/:id/unpublish", to: "articles#unpublish", as: :article_unpublish
        put "/users/:id/unpublish", to: "users#unpublish", as: :user_unpublish

        get "/users/search", to: "users#search"

        resources :related_articles, only: :index

        post "/reactions", to: "reactions#create"
        post "/reactions/toggle", to: "reactions#toggle"

        resources :recommended_articles_lists, only: %i[index show create update]

        resources :billboards, only: %i[index show create update] do
          post "preview", on: :collection
          put "unpublish", on: :member
        end
        # temporary keeping both routes while transitioning (renaming) display_ads => billboards
        resources :display_ads, only: %i[index show create update], controller: :billboards do
          post "preview", on: :collection
          put "unpublish", on: :member
        end

        resources :billboard_campaigns, only: %i[index show create update]

        resources :segments, controller: "audience_segments", only: %i[index show create destroy] do
          put "approve", on: :member
          get "users", on: :member
          put "add_users", on: :member
          put "remove_users", on: :member
        end

        resources :pages, only: %i[index show create update destroy] do
          post :preview, on: :collection
        end

        resources :embed_pages, only: %i[index show create update destroy] do
          post :preview, on: :collection
        end

        resources :tags, only: %i[create update] do
          member do
            post :moderators, action: :add_moderator
            delete :moderators, action: :remove_moderator
          end
        end

        resources :agent_sessions, only: %i[index show create] do
          collection do
            post :presign
          end
          member do
            get :raw_url
          end
        end

        resources :feedback_messages, only: %i[create update]
        resources :flag_appeals, only: :update

        resources :images, only: :create do
          post :generate, on: :collection
        end

        resources :organizations, only: %i[index create update destroy]
        patch "/organizations/:id/page_management", to: "organization_page_management#update"
        patch "/organizations/:id/directory", to: "organization_directory#update"
        get "/organizations/:organization_id/article_analytics", to: "organization_article_analytics#index"
        get "/organizations/:organization_id/article_reactions", to: "organization_article_reactions#index"

        scope("/users/:id") do
          constraints(role: /suspend|suspended|limited|spam|trusted|base_subscriber/) do
            put "/:role", to: "user_roles#update", as: "user_add_role"
          end

          constraints(role: /limited|spam|trusted|base_subscriber/) do
            delete "/:role", to: "user_roles#destroy", as: "user_remove_role"
          end
        end

        # V1-only admin user management API. Lives in the V1 block (not in the
        # shared config/routes/api.rb) because Api::V0::Admin::* controllers do
        # not implement these actions; placing the routes here scopes them to
        # callers using the application/vnd.forem.api-v1+json Accept header.
        resources :concepts, only: %i[index show update] do
          get :articles, on: :member
          get :search, on: :collection
        end

        resources :articles, only: [] do
          get :semantic_search, on: :collection
          resources :notices,
                    only: %i[index show create update destroy],
                    controller: "article_notices",
                    constraints: { article_id: /\d+/, id: /\d+/ }
        end

        namespace :admin do
          resources :users, only: %i[index show update] do
            collection do
              post "identities/bulk", to: "user_identities#bulk_create"
            end

            member do
              put :email, action: :update_email
              put :status, action: :update_status
              put :notification_settings, action: :update_notification_settings
              post :merge
            end

            resources :notes, only: %i[index create], controller: "user_notes"
            resources :identities, only: %i[index create destroy], controller: "user_identities"
          end

          resources :request_redirects, only: %i[index show create update destroy]
          resources :concepts, only: %i[index show create update destroy] do
            post :trigger_lookback, on: :member
          end
        end

        draw :api
      end

      scope module: :v0, constraints: ApiConstraints.new(version: 0, default: true) do
        post "/auth/mobile_exchange", to: "mobile_auth#create"
        draw :api
      end
    end

    namespace :notifications do
      resources :counts, only: [:index]
      resources :reads, only: [:create]
    end

    namespace :incoming_webhooks do
      get "/mailchimp/:secret/unsubscribe", to: "mailchimp_unsubscribes#index", as: :mailchimp_unsubscribe_check
      post "/mailchimp/:secret/unsubscribe", to: "mailchimp_unsubscribes#create", as: :mailchimp_unsubscribe
      resources :stripe_events, only: [:create]
    end

    resources :magic_links, only: %i[show create new]
    resources :bottom_items, only: [:index]

    resources :messages, only: [:create]
    resources :articles, only: %i[update create destroy] do
      patch "/admin_unpublish", to: "articles#admin_unpublish"
      patch "/admin_mark_as_spam", to: "articles#admin_mark_as_spam"
      patch "/admin_unmark_as_spam", to: "articles#admin_unmark_as_spam"
      patch "/admin_featured_toggle", to: "articles#admin_featured_toggle"
    end
    resources :events, only: %i[index]
    get "/meetups", to: "events#meetups", as: :meetups
    get "/conferences", to: "events#conferences", as: :conferences
    get "/calendar", to: "calendar#index"
    get "events/:event_name_slug/:event_variation_slug", to: "events#show", as: :event
    get "events/:event_name_slug/:event_variation_slug/p/:page_suffix", to: "events#show", as: :event_custom_page
    get "events/:event_name_slug/:event_variation_slug/embed/:slug_suffix",
        to: "organization_embeds#show",
        as: :event_embed_page
    get "events/:event_name_slug/:event_variation_slug/signup_status", to: "event_signups#status",
                                                                       as: :event_signup_status
    post "events/:event_name_slug/:event_variation_slug/signup", to: "event_signups#create", as: :event_signup
    delete "events/:event_name_slug/:event_variation_slug/signup", to: "event_signups#destroy"
    resources :article_mutes, only: %i[update]
    resources :comments, only: %i[create update destroy] do
      patch "/hide", to: "comments#hide"
      patch "/unhide", to: "comments#unhide"
      patch "/admin_delete", to: "comments#admin_delete"
      collection do
        post "/moderator_create", to: "comments#moderator_create"
      end
    end
    resources :comment_mutes, only: %i[update]
    resources :users, only: %i[index show], defaults: { format: :json } do # internal API
      member do
        put "spam", to: "users#toggle_spam"
        delete "spam", to: "users#toggle_spam"
      end
      collection do
        resources :devices, only: %i[create destroy]
      end
    end
    namespace :users do
      resource :settings, only: %i[update]
      resource :notification_settings, only: %i[update]
    end
    namespace :feeds do
      resources :sources, only: %i[create update destroy]
      resources :xml_imports, only: %i[create]
    end
    resources :users, only: %i[update]
    resources :reactions, only: %i[index create]
    resources :favorites, only: %i[create]
    resources :response_templates, only: %i[index create edit update destroy]
    resources :feedback_messages, only: %i[index create]
    get "/appeal", to: "flag_appeals#new", as: :appeal
    post "/appeal", to: "flag_appeals#create"
    get "/appeal/success", to: "flag_appeals#show", as: :appeal_success
    get "/orgs/:slug/preview", to: "organization_directory#preview", as: :organization_directory_preview
    get "/orgs", to: "organization_directory#index", as: :organization_directory
    resources :organizations, only: %i[update create destroy]
    resources :follows, only: %i[show create] do
      collection do
        get "/bulk_show", to: "follows#bulk_show"
        patch "/bulk_update", to: "follows#bulk_update"
      end
    end
    resources :image_uploads, only: [:create]
    resources :agent_sessions, only: %i[index new create show edit update destroy] do
      collection do
        post :presign
      end
      member do
        get :raw_url
      end
    end
    resources :ai_image_generations, only: [:create]
    resources :ai_chats, only: %i[index create]
    resources :notifications, only: [:index]
    resources :co_author_invitations, only: [] do
      get :candidates, on: :collection, defaults: { format: :json }
      member do
        patch :accept
        patch :decline
      end
    end
    resources :organization_invitations, only: [] do
      member do
        patch :accept
        patch :decline
      end
    end
    resources :tags, only: [:index] do
      collection do
        get "/suggest", to: "tags#suggest", defaults: { format: :json }
        get "/bulk", to: "tags#bulk", defaults: { format: :json }
      end
    end
    resources :trending, param: :slug, only: %i[index show], controller: :trends
    get "/trends", to: redirect { |path_params, _req|
      locale = path_params[:locale]
      locale ? "/locale/#{locale}/trending" : "/trending"
    }
    get "/trends/:slug", to: redirect { |path_params, _req|
      locale = path_params[:locale]
      slug = path_params[:slug]
      locale ? "/locale/#{locale}/trending/#{slug}" : "/trending/#{slug}"
    }
    resources :stripe_active_cards, only: %i[create update destroy]
    resources :stripe_subscriptions, only: %i[new edit destroy]
    resources :github_repos, only: %i[index] do
      collection do
        post "/update_or_create", to: "github_repos#update_or_create"
      end
    end
    resources :videos, only: %i[index create new]
    resources :subforems, only: %i[index new edit update] do
      member do
        post :add_tag
        delete :remove_tag
        post :create_navigation_link
        patch "update_navigation_link/:navigation_link_id", to: "subforems#update_navigation_link",
                                                            as: :update_navigation_link
        delete :destroy_navigation_link
        get :new_page
        post :create_page
        get "edit_page/:page_id", to: "subforems#edit_page", as: :edit_page
        patch "update_page/:page_id", to: "subforems#update_page", as: :update_page
        delete "destroy_page/:page_id", to: "subforems#destroy_page", as: :destroy_page
      end
    end
    get "/manage", to: "subforems#edit", as: :manage_subforem
    resources :video_states, only: [:create]
    resources :twilio_tokens, only: [:show]
    resources :tag_adjustments, only: %i[create destroy]
    resources :rating_votes, only: [:create]
    resources :page_views, only: %i[create update]
    resources :insights, only: %i[create]
    resources :feed_events, only: %i[create]
    resources :feed_config_visits, only: %i[create]
    resources :credits, only: %i[index new create] do
      get "purchase", on: :collection, to: "credits#new"
    end
    resources :reading_list_items, only: [:update]
    resources :poll_votes, only: %i[show create]
    resources :polls, only: [] do
      resources :poll_text_responses, only: [:create]
    end
    resources :poll_skips, only: [:create]

    resources :poll_skips, only: [:create]

    get "/survey/:slug", to: "surveys#show", as: :survey
    resources :surveys, only: [] do
      member do
        get :votes
      end
    end

    resources :profile_pins, only: %i[create update]
    # temporary keeping both routes while transitioning (renaming) display_ads => billboards
    resources :display_ad_events, only: [:create], controller: :billboard_events
    resources :billboard_events, only: [:create]
    # Alias for reporting in case "events" triggers spam filters
    post "/bb_tabulations", to: "billboard_events#create", as: :bb_tabulations
    patch "/bb_tabulations/:id", to: "billboard_events#update"

    resources :badges, only: [:index]
    # Individual badge pages were folded into /badges; keep old links working.
    get "/badge/:slug", to: redirect("/badges#%{slug}")
    resources :user_blocks, param: :blocked_id, only: %i[show create destroy]
    resources :podcasts, only: %i[new create]
    resources :article_approvals, only: %i[create]
    resources :sidebars, only: %i[show]
    resources :profile_preview_cards, only: %i[show]
    resources :user_subscriptions, only: %i[create] do
      collection do
        get "/subscribed", action: "subscribed"
      end
    end

    namespace :followings, defaults: { format: :json } do
      get :users
      get :tags
      get :organizations
      get :podcasts
    end

    resource :onboarding, only: %i[show update] do
      member do
        patch :checkbox, defaults: { format: :json }
        patch :notifications, defaults: { format: :json }
        patch :custom_actions, defaults: { format: :json }
        get :tags, defaults: { format: :json }
        get :users_and_organizations, defaults: { format: :json }
        get :newsletter, defaults: { format: :json }
      end
    end

    resources :profiles, only: %i[update]
    resources :profile_field_groups, only: %i[index], defaults: { format: :json }

    resources :liquid_tags, only: %i[index], defaults: { format: :json }

    resources :discussion_locks, only: %i[create destroy]

    get "/verify_email_ownership", to: "email_authorizations#verify", as: :verify_email_authorizations
    get "/search/tags", to: "search#tags"
    get "/search/usernames", to: "search#usernames"
    get "/search/feed_content", to: "search#feed_content"
    get "/search/reactions", to: "search#reactions"
    get "/notifications/:filter", to: "notifications#index", as: :notifications_filter
    get "/notifications/:filter/:org_id", to: "notifications#index", as: :notifications_filter_org
    get "/notification_subscriptions/:notifiable_type/:notifiable_id", to: "notification_subscriptions#show"
    post "/notification_subscriptions/:notifiable_type/:notifiable_id", to: "notification_subscriptions#upsert"
    get "email_subscriptions/unsubscribe"
    # RFC 8058 one-click unsubscribe: mailbox providers POST to the same URL.
    post "email_subscriptions/unsubscribe", to: "email_subscriptions#unsubscribe"

    get "/internal", to: redirect("/admin")
    get "/internal/:path", to: redirect("/admin/%{path}")

    get "/async_info/base_data", to: "async_info#base_data", defaults: { format: :json }
    get "/async_info/navigation_links", to: "async_info#navigation_links"

    get "auth_pass/iframe", to: "auth_pass#iframe", as: :auth_pass_iframe
    post "auth_pass/token_login", to: "auth_pass#token_login", as: :auth_pass_token_login

    # Billboards
    scope "/:username/:slug" do
      get "/billboards/:placement_area", to: "billboards#show", as: :article_billboard_full
      get "/bb/:placement_area", to: "billboards#show"
      get "/#{ENV.fetch('PRIOR_BILLBOARD_URL_COMPONENT', 'bb')}/:placement_area", to: "billboards#show"
      get "/#{ENV.fetch('BILLBOARD_URL_COMPONENT', 'bb')}/:placement_area", to: "billboards#show",
                                                                            as: :article_billboard
      # temporary keeping both routes while transitioning (renaming) display_ads => billboards
      get "/display_ads/:placement_area", to: "billboards#show"
    end
    get "/billboards/:placement_area", to: "billboards#show", as: :billboard_full
    get "/bb/:placement_area", to: "billboards#show"
    get "/#{ENV.fetch('PRIOR_BILLBOARD_URL_COMPONENT', 'bb')}/:placement_area", to: "billboards#show"
    get "/#{ENV.fetch('BILLBOARD_URL_COMPONENT', 'bb')}/:placement_area", to: "billboards#show", as: :billboard
    # temporary keeping both routes while transitioning (renaming) display_ads => billboards
    get "/display_ads/:placement_area", to: "billboards#show"
    get "/related_card/:article_id", to: "related_cards#show", as: :related_card

    # Settings
    post "users/join_org", to: "users#join_org"
    post "users/leave_org/:organization_id", to: "users#leave_org", as: :users_leave_org
    post "users/add_org_admin", to: "users#add_org_admin"
    post "users/remove_org_admin", to: "users#remove_org_admin"
    post "users/remove_from_org", to: "users#remove_from_org"
    delete "users/remove_identity", to: "users#remove_identity"
    delete "users/email_change", to: "users#cancel_email_change", as: :cancel_email_change
    post "users/request_destroy", to: "users#request_destroy", as: :user_request_destroy
    get "users/confirm_destroy/:token", to: "users#confirm_destroy", as: :user_confirm_destroy
    delete "users/full_delete", to: "users#full_delete", as: :user_full_delete
    post "organizations/generate_new_secret", to: "organizations#generate_new_secret"
    post "organizations/:id/invite", to: "organizations#invite", as: :organization_invite
    get "organizations/confirm_invitation/:token", to: "organizations#confirm_invitation",
                                                   as: :organization_confirm_invitation
    post "organizations/confirm_invitation/:token", to: "organizations#confirm_invitation"
    post "users/api_secrets", to: "api_secrets#create", as: :users_api_secrets
    delete "users/api_secrets/:id", to: "api_secrets#destroy", as: :users_api_secret
    post "users/update_password", to: "users#update_password", as: :user_update_password

    # Internal Admin API
    # put "/users/:id/spam", to: "users#toggle_spam", as: :user_toggle_spam
    # delete "/users/:id/spam", to: "users#toggle_spam", as: :user_toggle_spam

    # The priority is based upon order of creation: first created -> highest priority.
    # See how all your routes lay out with "rake routes".

    # You can have the root of your site routed with "root
    get "/robots.:format", to: "pages#robots"
    get "/llms.:format", to: "pages#llms"

    # Canonical location of the generated OpenAPI description, plus redirects from the
    # paths automated clients commonly probe for a spec before falling back to guessing.
    get "/api/v1/openapi.json", to: "pages#openapi", defaults: { format: "json" }
    %w[
      /openapi.json
      /api-docs
      /api_docs
      /api/docs
      /api/v1/docs
      /api/v1/docs/api_v1.json
      /api_docs/v1.json
      /swagger/v1/api_v1.json
      /.well-known/openapi.json
    ].each do |probe_path|
      get probe_path, to: redirect("/api/v1/openapi.json"), format: false
    end
    get "/api", to: redirect("https://developers.forem.com/api")
    get "/privacy", to: "pages#privacy"
    get "/terms", to: "pages#terms"
    get "/contact", to: "pages#contact"
    get "/code-of-conduct", to: "pages#code_of_conduct"
    get "/report-abuse", to: "pages#report_abuse"
    get "/welcome", to: "pages#welcome"
    get "/challenge", to: "pages#challenge"
    get "/checkin", to: "pages#checkin"
    get "/💸", to: redirect("t/hiring")
    get "/survey", to: redirect("https://dev.to/ben/final-thoughts-on-the-state-of-the-web-survey-44nn")
    get "/search", to: "stories/articles_search#index"
    get "/community", to: "community#index", as: :community
    get "/:slug/members", to: "organizations#members", as: :organization_members
    get "/:slug/settings", to: "organization_settings#edit", as: :organization_settings
    patch "/:slug/settings", to: "organization_settings#update"
    post "/:slug/settings/verify", to: "organization_settings#request_verification",
                                   as: :organization_request_verification
    post "/:slug/settings/preview", to: "organization_settings#preview", as: :organization_settings_preview
    get "/:slug/settings/pages", to: "organization_pages#index", as: :organization_pages
    get "/:slug/settings/pages/new", to: "organization_pages#new", as: :new_organization_page
    post "/:slug/settings/pages", to: "organization_pages#create"
    get "/:slug/settings/pages/:id/edit", to: "organization_pages#edit", as: :edit_organization_page
    patch "/:slug/settings/pages/:id", to: "organization_pages#update", as: :update_organization_page
    patch "/:slug/settings/pages/:id/reorder", to: "organization_pages#reorder",
                                                 as: :reorder_organization_page
    delete "/:slug/settings/pages/:id", to: "organization_pages#destroy", as: :organization_page
    post "/:slug/settings/pages/preview", to: "organization_pages#preview", as: :organization_pages_preview
    get "/:slug/settings/lead_forms", to: "organization_lead_forms#index", as: :organization_lead_forms
    post "/:slug/settings/lead_forms", to: "organization_lead_forms#create"
    get "/:slug/settings/lead_forms/:id/edit", to: "organization_lead_forms#edit", as: :edit_organization_lead_form
    patch "/:slug/settings/lead_forms/:id", to: "organization_lead_forms#update", as: :update_organization_lead_form
    delete "/:slug/settings/lead_forms/:id", to: "organization_lead_forms#destroy", as: :organization_lead_form
    patch "/:slug/settings/lead_forms/:id/toggle", to: "organization_lead_forms#toggle",
                                                   as: :organization_lead_form_toggle
    get "/:slug/settings/lead_forms/:id/submissions", to: "organization_lead_forms#submissions",
                                                      as: :organization_lead_form_submissions
    post "/:slug/profile_pins", to: "organization_profile_pins#create", as: :organization_profile_pins
    delete "/:slug/profile_pins/:id", to: "organization_profile_pins#destroy", as: :organization_profile_pin
    post "/lead_submissions", to: "lead_submissions#create"
    get "/lead_submissions/check", to: "lead_submissions#check"
    post "articles/preview", to: "articles#preview"
    post "comments/preview", to: "comments#preview"
    post "comments/subscribe", to: "notification_subscriptions#create"
    post "subscription/unsubscribe", to: "notification_subscriptions#destroy"

    # These routes are required by links in the sites and will most likely to be replaced by a db page
    get "/about", to: "pages#about"
    get "/security", to: "pages#bounty"
    get "/community-moderation", to: "pages#community_moderation"
    get "/faq", to: "pages#faq"
    get "/page/post-a-job", to: "pages#post_a_job"
    get "/tag-moderation", to: "pages#tag_moderation"
    get "/leaderboard", to: "leaderboards#index", as: :leaderboard

    get "/mod", to: "moderations#index", as: :mod
    get "/mod/:tag", to: "moderations#index"

    post "/fallback_activity_recorder", to: "ga_events#create"

    get "/page/:slug", to: "pages#show"

    scope "p" do
      pages_actions = %w[welcome editor_guide publishing_from_rss_guide markdown_basics].freeze
      pages_actions.each do |action|
        get action, action: action, controller: "pages"
      end
    end

    # Redirect previous settings changed after https://github.com/forem/forem/pull/11347
    get "/settings/integrations", to: redirect("/settings/extensions")
    get "/settings/misc", to: redirect("/settings")
    get "/settings/password", to: redirect("/settings/account")
    get "/settings/publishing-from-rss", to: redirect("/settings/extensions")
    get "/settings/ux", to: redirect("/settings/customization")

    get "/settings/profile-studio", to: "profile_drafts#edit", as: :profile_draft
    patch "/settings/profile-studio", to: "profile_drafts#update"
    get "/settings/(:tab)", to: "users#edit", as: :user_settings
    get "/settings/:tab/:org_id", to: "users#edit", constraints: { tab: /organization/ }
    get "/settings/:tab/:id", to: "users#edit", constraints: { tab: /response-templates/ }
    get "/signout_confirm", to: "users#signout_confirm"
    get "/menu", to: "menus#show"
    get "/dashboard", to: "dashboards#show"
    get "/dashboard/sidebar", to: "dashboards#sidebar"
    get "/dashboard/series", to: "dashboard_series#index"
    delete "/dashboard/series/:id", to: "dashboard_series#destroy", as: :dashboard_series_collection
    get "/dashboard/analytics", to: "dashboards#analytics"
    get "dashboard/analytics/org/:org_id", to: "dashboards#analytics", as: :dashboard_analytics_org
    get "dashboard/following", to: "dashboards#following_tags"
    get "dashboard/following_tags", to: "dashboards#following_tags"
    get "dashboard/following_users", to: "dashboards#following_users"
    get "dashboard/following_organizations", to: "dashboards#following_organizations"
    get "dashboard/following_podcasts", to: "dashboards#following_podcasts"
    get "dashboard/hidden_tags", to: "dashboards#hidden_tags"
    get "dashboard/gems", to: "dashboards#gems", as: :dashboard_gems
    get "dashboard/feed_imports", to: "dashboards#feed_imports"
    get "/dashboard/subscriptions", to: "dashboards#subscriptions"
    scope "/dashboard", as: :dashboard do
      resources :embed_pages, controller: "user_embed_pages", only: %i[index new create edit update destroy] do
        collection do
          post :preview
        end
      end
    end
    get "/dashboard/:which", to: "dashboards#followers", constraints: { which: /user_followers/ }
    get "/dashboard/:which/:org_id", to: "dashboards#show",
                                     constraints: {
                                       which: /organization/
                                     }
    get "/dashboard/:username", to: "dashboards#show", as: :dashboard_show_user

    get "/leadership", to: "leadership_dashboards#show", as: :leadership
    get "/leadership/:section", to: "leadership_dashboards#show", as: :leadership_section
    get "/curation", to: "leadership_dashboards#show", as: :curation
    get "/curation/:section", to: "leadership_dashboards#show", as: :curation_section

    unless Rails.env.production?
      get "/rails/mailers", to: "rails/mailers#index"
      get "/rails/mailers/*path", to: "rails/mailers#preview"

      get "dev_tools", to: "dev_tools#index"
      post "dev_tools/sign_in_as", to: "dev_tools#sign_in_as"
    end

    article_subpaths = %w[
      comments moderate admin mod actions_panel manage edit
      delete_confirm discussion_lock_confirm discussion_unlock_confirm stats
    ].freeze
    embed_route_constraint = lambda do |req|
      req.GET["mode"] == "embed" || article_subpaths.exclude?(req.path_parameters[:slug_suffix])
    end
    get "/embed/:embeddable", to: "liquid_embeds#show", as: "liquid_embed"
    get "/:org_slug/embed/:slug_suffix", to: "organization_embeds#show",
                                         as: :organization_embed_page,
                                         constraints: embed_route_constraint

    # serviceworkers
    get "/serviceworker", to: "service_worker#index"
    get "/manifest", to: "service_worker#manifest"

    # open search
    get "/open-search", to: "open_search#show",
                        constraints: { format: /xml/ }

    get "/new", to: "articles#new"
    get "/new/:template", to: "articles#new"

    get "/pod", to: "podcast_episodes#index"
    get "/podcasts", to: redirect("pod")
    get "/readinglist", to: "reading_list_items#index"
    get "/readinglist/:view", to: "reading_list_items#index", constraints: { view: /archive/ }

    get "/feed", to: "articles#feed", as: "feed", defaults: { format: "rss" }
    get "/feed/tag/:tag", to: "articles#feed", as: "tag_feed", defaults: { format: "rss" }
    get "/feed/latest", to: "articles#feed", as: "latest_feed", defaults: { format: "rss" }
    get "/feed/:username", to: "articles#feed", as: "user_feed", defaults: { format: "rss" }
    get "/rss", to: "articles#feed", defaults: { format: "rss" }

    get "/tag/:tag", to: "stories/tagged_articles#index"
    get "/t/:tag", to: "stories/tagged_articles#index", as: :tag
    get "/t/:tag/top/:timeframe", to: "stories/tagged_articles#index"
    get "/t/:tag/page/:page", to: "stories/tagged_articles#index"
    get "/t/:tag/:timeframe", to: "stories/tagged_articles#index",
                              constraints: { timeframe: /latest/ }

    get "/t/:tag/edit", to: "tags#edit", as: :edit_tag
    get "/t/:tag/videos", to: "videos#index"
    get "/t/:tag/admin", to: "tags#admin"
    patch "/tag/:id", to: "tags#update"

    get "/top/:timeframe", to: "stories#index"

    get "/:feed_type/:timeframe", to: "stories#index",
                                  constraints: { feed_type: /following/, timeframe: /latest|latest_less_filtered/ }

    get "/:timeframe", to: "stories#index", constraints: { timeframe: /latest|latest_less_filtered/ }
    get "/:feed_type", to: "stories#index", constraints: { feed_type: /discover|following|curated/ }

    get "/:username/series", to: "collections#index", as: "user_series"
    get "/:username/series/:id", to: "collections#show"

    # Legacy comment format (might still be floating around app, and external links)
    get "/:username/:slug/comments", to: "comments#index"
    get "/:username/:slug/comments/:id_code", to: "comments#index"
    get "/:username/:slug/comments/:id_code/edit", to: "comments#edit"
    get "/:username/:slug/comments/:id_code/delete_confirm", to: "comments#delete_confirm"

    # Proper link format
    get "/:username/comment/:id_code", to: "comments#index"
    get "/:username/comment/:id_code/edit", to: "comments#edit"
    get "/:username/comment/:id_code/delete_confirm", to: "comments#delete_confirm"
    get "/:username/comment/:id_code/mod", to: "moderations#comment"
    get "/:username/comment/:id_code/settings", to: "comments#settings"

    get "/:username/:slug/:view", to: "stories#show",
                                  constraints: { view: /moderate|admin/ }
    get "/:username/:slug/mod", to: "moderations#article"
    get "/:username/:slug/actions_panel", to: "moderations#actions_panel"
    get "/:username/:slug/manage", to: "articles#manage", as: :article_manage
    patch "/:username/:slug/manage/organization_notice",
          to: "articles#save_organization_notice", as: :article_manage_organization_notice
    delete "/:username/:slug/manage/organization_notice", to: "articles#remove_organization_notice"
    get "/:username/:slug/edit", to: "articles#edit"
    get "/:username/:slug/delete_confirm", to: "articles#delete_confirm"
    get "/:username/:slug/discussion_lock_confirm", to: "articles#discussion_lock_confirm"
    get "/:username/:slug/discussion_unlock_confirm", to: "articles#discussion_unlock_confirm"
    get "/:username/:slug/stats", to: "articles#stats"
    get "/:username/:view", to: "stories#index",
                            constraints: { view: /comments|moderate|admin/ }
    get "/:username/:slug", to: "stories#show"
    get "/:sitemap", to: "sitemaps#show",
                     constraints: { format: /xml/, sitemap: /sitemap-.+/ }
    get "/:username/p/:page_suffix", to: "stories#index", as: "organization_custom_page",
                                     constraints: { format: /html|md/ }
    get "/:username", to: "stories#index", as: "user_profile", # No txt format
                      constraints: { format: /html|md/ }
    get "/:slug", to: "pages#show",
                  constraints: { format: /txt/ }
    get "/:slug_0/:slug_1", to: "pages#show", as: :page_0_1
    get "/:slug_0/:slug_1/:slug_2", to: "pages#show", as: :page_0_1_2
    get "/:slug_0/:slug_1/:slug_2/:slug_3", to: "pages#show", as: :page_0_1_2_3
    get "/:slug_0/:slug_1/:slug_2/:slug_3/:slug_4", to: "pages#show", as: :page_0_1_2_3_4
    get "/:slug_0/:slug_1/:slug_2/:slug_3/:slug_4/:slug_5", to: "pages#show", as: :page_0_1_2_3_4_5
    root "stories#index"
  end
end

# rubocop:enable Metrics/BlockLength
