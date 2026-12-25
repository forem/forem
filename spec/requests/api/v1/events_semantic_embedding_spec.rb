require "rails_helper"

RSpec.describe "Event semantic embeddings" do
  let(:bot) { create(:user).tap { |user| user.add_role(:single_resource_admin, Event) } }
  let(:public_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:headers) { public_headers.merge("api-key" => create(:api_secret, user: bot).secret) }
  let(:embedding) { Array.new(768, 0.25) }
  let(:event) { create(:event, semantic_embedding: embedding) }

  it "stores and replaces an embedding with an Event resource admin key", :aggregate_failures do
    post "/api/events", params: { event: attributes_for(:event).merge(semantic_embedding: embedding) },
                        headers: headers, as: :json
    expect(response).to have_http_status(:created)
    created = Event.find(response.parsed_body.fetch("id"))
    expect(created.semantic_embedding).to eq(embedding)

    replacement = Array.new(768, -0.5)
    put "/api/events/#{created.id}", params: { event: { semantic_embedding: replacement } }, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(created.reload.semantic_embedding).to eq(replacement)
  end

  it "accepts an embedding from an administrator through V0" do
    secret = create(:api_secret, user: create(:user, :super_admin))
    post "/api/events", params: { event: attributes_for(:event).merge(semantic_embedding: embedding) },
                        headers: { "api-key" => secret.secret }, as: :json

    expect(response).to have_http_status(:created)
    expect(Event.find(response.parsed_body.fetch("id")).semantic_embedding).to eq(embedding)
  end

  it "rejects wrong dimensions without replacing the stored vector", :aggregate_failures do
    payload = { event: { semantic_embedding: [1.0, 2.0, 3.0] } }
    put "/api/events/#{event.id}", params: payload, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body.fetch("error").join).to match(/semantic embedding/i)
    expect(event.reload.semantic_embedding).to eq(embedding)
  end

  it "rejects nonnumeric elements" do
    invalid = embedding.dup
    invalid[0] = "invalid"
    put "/api/events/#{event.id}", params: { event: { semantic_embedding: invalid } }, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "rejects arrays containing null elements without replacing the stored vector", :aggregate_failures do
    put "/api/events/#{event.id}", params: { event: { semantic_embedding: [nil, *embedding] } },
                                   headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(event.reload.semantic_embedding).to eq(embedding)
  end

  it "clears a stored embedding when null is explicitly sent", :aggregate_failures do
    put "/api/events/#{event.id}", params: { event: { semantic_embedding: nil } }, headers: headers, as: :json

    expect(response).to have_http_status(:ok)
    expect(event.reload.semantic_embedding).to be_nil
  end

  it "prevents regular users from replacing the embedding" do
    user_headers = public_headers.merge("api-key" => create(:api_secret, user: create(:user)).secret)
    put "/api/events/#{event.id}", params: { event: { semantic_embedding: Array.new(768, 0.5) } },
                                   headers: user_headers, as: :json

    expect(response).to have_http_status(:unauthorized)
    expect(event.reload.semantic_embedding).to eq(embedding)
  end

  it "omits embeddings from public detail and list responses", :aggregate_failures do
    get "/api/events/#{event.id}", headers: public_headers
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).not_to have_key("semantic_embedding")

    get "/api/events", headers: public_headers
    expect(response.parsed_body.pluck("id")).to include(event.id)
    expect(response.parsed_body).to all(exclude("semantic_embedding"))
  end

  it "clears semantic_embedding on fork unless a fresh vector is explicitly supplied", :aggregate_failures do
    post "/api/events/#{event.id}/fork", headers: headers, as: :json
    expect(response).to have_http_status(:created)
    forked_default = Event.find(response.parsed_body.fetch("id"))
    expect(forked_default.semantic_embedding).to be_nil

    replacement = Array.new(768, 0.75)
    post "/api/events/#{event.id}/fork", params: { event: { semantic_embedding: replacement } },
                                         headers: headers, as: :json
    expect(response).to have_http_status(:created)
    forked_with_vector = Event.find(response.parsed_body.fetch("id"))
    expect(forked_with_vector.semantic_embedding).to eq(replacement)
  end

  it "filters semantic_embedding from request parameter logs" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter(event: { title: "Talk", semantic_embedding: embedding })

    expect(filtered).to eq(event: { title: "Talk", semantic_embedding: "[FILTERED]" })
  end

  it "skips edge cache purges and broadcast billboard rewrites on embedding-only updates", :aggregate_failures do
    broadcast = create(
      :event,
      type_of: :live_stream,
      broadcast_config: :global_broadcast,
      published: true,
      start_time: 2.days.ago,
      end_time: 1.day.ago,
      primary_stream_url: "https://www.youtube.com/embed/dQw4w9WgXcQ",
    )
    billboard = Billboard.find_by(event_id: broadcast.id)
    expect(billboard).to be_present
    original_sku = billboard.dismissal_sku
    original_updated_at = billboard.updated_at

    allow(EdgeCache::PurgeByKeyWorker).to receive(:perform_async)

    put "/api/events/#{broadcast.id}",
        params: { event: { semantic_embedding: Array.new(768, 0.125) } },
        headers: headers,
        as: :json

    expect(response).to have_http_status(:ok)
    expect(EdgeCache::PurgeByKeyWorker).not_to have_received(:perform_async)
    expect(billboard.reload.dismissal_sku).to eq(original_sku)
    expect(billboard.updated_at).to eq(original_updated_at)

    put "/api/events/#{broadcast.id}",
        params: { event: { title: "Updated Broadcast Title" } },
        headers: headers,
        as: :json

    expect(response).to have_http_status(:ok)
    expect(EdgeCache::PurgeByKeyWorker).to have_received(:perform_async).at_least(:once)
  end
end
