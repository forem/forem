require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Podcast episode navigation" do
  let_it_be(:podcast) do
    RequestStore.clear!
    create(:podcast, title: "Night Shift Radio")
  end
  let_it_be(:pilot) { create(:podcast_episode, podcast: podcast, title: "Pilot", published_at: 3.weeks.ago) }
  let_it_be(:unreachable) do
    create(:podcast_episode, podcast: podcast, title: "Lost bonus", reachable: false, published_at: 2.weeks.ago)
  end
  let_it_be(:middle) { create(:podcast_episode, podcast: podcast, title: "Second act", published_at: 1.week.ago) }
  let_it_be(:finale) { create(:podcast_episode, podcast: podcast, title: "Finale", published_at: 1.day.ago) }
  let_it_be(:other_show_episode) { create(:podcast_episode, title: "Other show", published_at: 4.days.ago) }

  def episode_nav(label = "More episodes of Night Shift Radio")
    Nokogiri::HTML(response.body).css("nav").detect { |nav| nav["aria-label"] == label }
  end

  def link_summary(nav, rel)
    link = nav&.at_css("a[rel='#{rel}']")
    link && [link["href"], link.text.squish]
  end

  it "links an episode to the older and newer reachable episodes of the same show", :aggregate_failures do
    get "/#{podcast.slug}/#{middle.slug}"
    nav = episode_nav
    expect(link_summary(nav, "prev")).to eq(["/#{podcast.slug}/#{pilot.slug}", "Previous episode Pilot"])
    expect(link_summary(nav, "next")).to eq(["/#{podcast.slug}/#{finale.slug}", "Next episode Finale"])
    expect(nav.text).not_to include("Lost bonus", "Other show")
    expect(response.headers["Surrogate-Key"].split).to include("podcasts/#{podcast.slug}")
  end

  it "shows only the available direction at either end of the show", :aggregate_failures do
    get "/#{podcast.slug}/#{pilot.slug}"
    expect(link_summary(episode_nav, "prev")).to be_nil
    expect(link_summary(episode_nav, "next")).to eq(["/#{podcast.slug}/#{middle.slug}", "Next episode Second act"])

    get "/#{podcast.slug}/#{finale.slug}"
    expect(link_summary(episode_nav, "prev")).to eq(["/#{podcast.slug}/#{middle.slug}", "Previous episode Second act"])
    expect(link_summary(episode_nav, "next")).to be_nil
  end

  it "orders episodes that share a publish date by when they were imported", :aggregate_failures do
    morning, evening = create_list(:podcast_episode, 2, podcast: podcast, published_at: 2.days.ago.beginning_of_day)

    get "/#{podcast.slug}/#{morning.slug}"
    expect(link_summary(episode_nav, "prev")&.first).to eq("/#{podcast.slug}/#{middle.slug}")
    expect(link_summary(episode_nav, "next")&.first).to eq("/#{podcast.slug}/#{evening.slug}")

    get "/#{podcast.slug}/#{evening.slug}"
    expect(link_summary(episode_nav, "prev")&.first).to eq("/#{podcast.slug}/#{morning.slug}")
    expect(link_summary(episode_nav, "next")&.first).to eq("/#{podcast.slug}/#{finale.slug}")
  end

  it "skips siblings whose slug is blank or shared with another episode of the show", :aggregate_failures do
    create(:podcast_episode, podcast: podcast, published_at: 6.days.ago).update_column(:slug, middle.slug)
    create(:podcast_episode, podcast: podcast, published_at: 5.days.ago).update_column(:slug, "")
    twin = create(:podcast_episode, podcast: podcast, published_at: 10.days.ago)
    create(:podcast_episode, podcast: podcast, published_at: 4.days.ago).update_column(:slug, twin.slug)

    get "/#{podcast.slug}/#{middle.slug}"
    expect(link_summary(episode_nav, "prev")&.first).to eq("/#{podcast.slug}/#{pilot.slug}")
    expect(link_summary(episode_nav, "next")&.first).to eq("/#{podcast.slug}/#{finale.slug}")
  end

  it "leaves the navigation out for a show's only episode or an undated episode", :aggregate_failures do
    lone_show = other_show_episode.podcast
    get "/#{lone_show.slug}/#{other_show_episode.slug}"
    expect(response).to have_http_status(:ok)
    expect(episode_nav("More episodes of #{lone_show.title}")).to be_nil

    undated = create(:podcast_episode, podcast: podcast, title: "Undated", published_at: nil)
    get "/#{podcast.slug}/#{undated.slug}"
    expect(response).to have_http_status(:ok)
    expect(episode_nav).to be_nil
  end

  it "renders the same public navigation for signed-in members" do
    get "/#{podcast.slug}/#{middle.slug}"
    signed_out_nav = episode_nav.to_html

    sign_in create(:user)
    get "/#{podcast.slug}/#{middle.slug}"
    expect(episode_nav.to_html).to eq(signed_out_nav)
  end

  it "purges the show's cached episode pages when one of its episodes is deleted", :aggregate_failures do
    pulled = create(:podcast_episode, podcast: podcast, title: "Pulled", published_at: 3.days.ago)
    allow(EdgeCache::PurgeByKey).to receive(:call)

    sidekiq_perform_enqueued_jobs(only: Podcasts::BustCacheWorker) { pulled.destroy }

    expect(EdgeCache::PurgeByKey).to have_received(:call)
      .with(array_including("podcasts/#{podcast.slug}"), fallback_paths: array_including("/#{podcast.slug}"))
    get "/#{podcast.slug}/#{middle.slug}"
    expect(link_summary(episode_nav, "next")&.first).to eq("/#{podcast.slug}/#{finale.slug}")
  end

  it "busts a deleted show once rather than once per episode" do
    show = create(:podcast)
    create_list(:podcast_episode, 3, podcast: show)

    sidekiq_assert_enqueued_jobs(1, only: Podcasts::BustCacheWorker) { show.destroy }
  end

  it "keeps the locale prefix and localizes the labels", :aggregate_failures do
    get "/locale/fr/#{podcast.slug}/#{middle.slug}"
    nav = episode_nav("Autres épisodes de Night Shift Radio")
    expect(link_summary(nav, "prev")).to eq(["/locale/fr/#{podcast.slug}/#{pilot.slug}", "Épisode précédent Pilot"])
    expect(link_summary(nav, "next")).to eq(["/locale/fr/#{podcast.slug}/#{finale.slug}", "Épisode suivant Finale"])

    get "/locale/pt/#{podcast.slug}/#{middle.slug}"
    nav = episode_nav("Mais episódios de Night Shift Radio")
    expect(link_summary(nav, "prev")).to eq(["/locale/pt/#{podcast.slug}/#{pilot.slug}", "Episódio anterior Pilot"])
    expect(link_summary(nav, "next")).to eq(["/locale/pt/#{podcast.slug}/#{finale.slug}", "Próximo episódio Finale"])

    # The Portuguese copy must not leak into the default English page.
    get "/#{podcast.slug}/#{middle.slug}"
    expect(link_summary(episode_nav, "next")).to eq(["/#{podcast.slug}/#{finale.slug}", "Next episode Finale"])
  end
end
