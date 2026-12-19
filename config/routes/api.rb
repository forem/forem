resources :badges, only: %i[index show create update destroy]
resources :badge_achievements, only: %i[index show create destroy]

namespace :admin do
  resources :users, only: [:create]
end

resources :articles, only: %i[index show create update] do
  collection do
    get "/search", to: "articles#search"
    post "/preview", to: "articles#preview"
    get "me(/:status)", to: "articles#me", constraints: { status: /published|unpublished|all/ }
    get "/:username/:slug", to: "articles#show_by_slug"
    get "/latest", to: "articles#index", defaults: { sort: "desc" }
  end
end

resources :subforems, only: [:index]
resources :trends, only: %i[index show], param: :id_or_slug do
  resources :articles, only: [:index], to: "trends#articles"
end
resources :comments, only: %i[index show] do
  collection do
    post :preview
  end
end
resources :videos, only: [:index]
resources :podcast_episodes, only: [:index]
resources :users, only: %i[show] do
  collection do
    get :me
  end
end
resources :tags, only: [:index] do
  collection do
    get :supported
  end
end
resources :follows, only: [:create] do
  collection do
    get :tags
  end
end
namespace :followers do
  get :users
  get :organizations
end
resources :readinglist, only: [:index]
get "/notifications/count", to: "notifications#count"

get "/analytics/totals", to: "analytics#totals"
get "/analytics/historical", to: "analytics#historical"
get "/analytics/past_day", to: "analytics#past_day"
get "/analytics/referrers", to: "analytics#referrers"
get "/analytics/top_contributors", to: "analytics#top_contributors"
get "/analytics/follower_engagement", to: "analytics#follower_engagement"
get "/analytics/dashboard", to: "analytics#dashboard"
get "/analytics/heatmap", to: "analytics#heatmap"

resources :health_checks, only: [] do
  collection do
    get :app
    get :database
    get :cache
  end
end

resources :profile_images, only: %i[show], param: :username

# The show route now handles the conventional "by id" lookup as well as by `username` (original way),
# so nested resources look up a param called organization_id_or_slug for now. (`username` is an alias for `slug`)
# Later on we may wish to refactor to a show route (and namespace for nested routes)
# that assumes an id has been given but can lookup by username if a query param is provided.
# however, this might cause friction with a consumer accustomed to lookups by username,
# so we may want to communicate such a change in advance before implementing it.
resources :organizations, only: [:show], param: :id_or_slug do
  resources :users, only: [:index], to: "organizations#users"
  resources :articles, only: [:index], to: "organizations#articles"
end

resources :surveys, only: %i[index show create update destroy], param: :id_or_slug do
  member do
    get :poll_votes
    get :poll_text_responses
  end
end

resources :events, only: %i[index show create update destroy] do
  member do
    patch :end_broadcast
    post :fork, action: :fork_event
    get :signups
    get :billboards
  end
  resources :memberships,
            only: %i[index create update destroy],
            controller: "event_memberships" do
    member do
      patch :reorder
    end
  end
  resources :pages,
            only: %i[index show create update destroy],
            controller: "event_pages" do
    member do
      patch :reorder
    end
    collection do
      post :preview
    end
  end
end

resource :instance, only: %i[show]

constraints(RailsEnvConstraint.new(allowed_envs: %w[test])) do
  resource :feature_flags, only: %i[create show destroy], param: :flag
end
