require "rails_helper"

RSpec.describe BillboardEventsController, type: :controller do
  include Devise::Test::ControllerHelpers

  let(:user) { create(:user) }
  let(:billboard) { create(:billboard, approved: true, published: true) }

  before do
    sign_in user
  end

  describe "POST #create" do
    let(:valid_params) do
      {
        billboard_event: {
          billboard_id: billboard.id,
          context_type: "home",
          category: "impression"
        }
      }
    end

    context "when creating an impression event" do
      it "enqueues the DataUpdateWorker for processing" do
        expect(Billboards::DataUpdateWorker).to receive(:perform_async).with(billboard.id.to_s)
        post :create, params: valid_params
        expect(response).to have_http_status(:ok)
      end

      it "records user_agent from the request" do
        request.env["HTTP_USER_AGENT"] = "CustomTestAgent/1.0"
        post :create, params: valid_params
        expect(BillboardEvent.last.user_agent).to eq("CustomTestAgent/1.0")
      end
    end

    context "when creating a non-impression event" do
      let(:click_params) do
        {
          billboard_event: {
            billboard_id: billboard.id,
            context_type: "home",
            category: "click"
          }
        }
      end

      it "enqueues the DataUpdateWorker for processing" do
        expect(Billboards::DataUpdateWorker).to receive(:perform_async).with(billboard.id.to_s)
        post :create, params: click_params
        expect(response).to have_http_status(:ok)
      end
    end

    it "records a partner impression without enqueuing a data update", :aggregate_failures do
      valid_params[:billboard_event][:category] = "partner_impression"

      expect { post :create, params: valid_params }.not_to change(Billboards::DataUpdateWorker.jobs, :size)

      expect(response).to have_http_status(:ok)
      event = BillboardEvent.find(response.parsed_body.fetch("id"))
      expect(event).to have_attributes(category: "partner_impression", seconds_visible: 0)
    end

    context "when event params are missing entirely" do
      it "does not raise an error and returns ok" do
        post :create, params: {}
        expect(response).to have_http_status(:ok)
      end
    end
  end
end
