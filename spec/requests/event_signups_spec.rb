require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "EventSignups" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:event) { create(:event, start_time: 2.days.from_now) }
  let_it_be(:challenge_event) { create(:event, type_of: :challenge, start_time: 2.days.from_now) }

  describe "POST /events/:event_name_slug/:event_variation_slug/signup" do
    context "when logged out" do
      it "redirects to the sign up path" do
        post event_signup_path(event.event_name_slug, event.event_variation_slug)
        expect(response).to redirect_to(new_magic_link_path)
      end
    end

    context "when logged in" do
      before { login_as(user) }

      it "creates an event signup and redirects back to the event show page" do
        expect do
          post event_signup_path(event.event_name_slug, event.event_variation_slug)
        end.to change(EventSignup, :count).by(1)

        expect(response).to redirect_to(event_path(event.event_name_slug, event.event_variation_slug))
        expect(flash[:notice]).to eq("You've successfully signed up for this event!")
      end

      it "does not duplicate signups if already signed up" do
        create(:event_signup, user: user, event: event)

        expect do
          post event_signup_path(event.event_name_slug, event.event_variation_slug)
        end.not_to change(EventSignup, :count)

        expect(response).to redirect_to(event_path(event.event_name_slug, event.event_variation_slug))
      end

      it "handles concurrent signups gracefully and treats it as success" do
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(EventSignup).to receive(:save!)
          .and_raise(ActiveRecord::RecordNotUnique.new("duplicate key"))
        # rubocop:enable RSpec/AnyInstance

        expect do
          post event_signup_path(event.event_name_slug, event.event_variation_slug)
        end.not_to change(EventSignup, :count)

        expect(response).to redirect_to(event_path(event.event_name_slug, event.event_variation_slug))
        expect(flash[:notice]).to eq("You've successfully signed up for this event!")
      end

      it "handles validation-level concurrent signups gracefully and treats it as success" do
        signup = build(:event_signup, user: user, event: event)
        signup.errors.add(:user_id, :taken, message: "has already signed up")
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(EventSignup).to receive(:save!).and_raise(ActiveRecord::RecordInvalid.new(signup))
        # rubocop:enable RSpec/AnyInstance

        expect do
          post event_signup_path(event.event_name_slug, event.event_variation_slug)
        end.not_to change(EventSignup, :count)

        expect(response).to redirect_to(event_path(event.event_name_slug, event.event_variation_slug))
        expect(flash[:notice]).to eq("You've successfully signed up for this event!")
      end
    end
  end

  describe "DELETE /events/:event_name_slug/:event_variation_slug/signup" do
    context "when logged out" do
      it "redirects to the login path" do
        delete event_signup_path(event.event_name_slug, event.event_variation_slug)
        expect(response).to redirect_to(new_magic_link_path)
      end
    end

    context "when logged in" do
      before { login_as(user) }

      it "deletes the event signup and redirects back" do
        create(:event_signup, user: user, event: event)

        expect do
          delete event_signup_path(event.event_name_slug, event.event_variation_slug)
        end.to change(EventSignup, :count).by(-1)

        expect(response).to redirect_to(event_path(event.event_name_slug, event.event_variation_slug))
        expect(flash[:notice]).to eq("You've removed your interest in this event.")
      end

      it "does not fail if the signup does not exist" do
        expect do
          delete event_signup_path(event.event_name_slug, event.event_variation_slug)
        end.not_to change(EventSignup, :count)

        expect(response).to redirect_to(event_path(event.event_name_slug, event.event_variation_slug))
      end
    end
  end

  describe "AJAX signup and status check" do
    describe "GET /events/:event_name_slug/:event_variation_slug/signup_status" do
      it "returns status false and correct button text for standard and challenge events when logged out",
         :aggregate_failures do
        get event_signup_status_path(event.event_name_slug, event.event_variation_slug)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("signed_up" => false, "button_text" => "I'm Interested")

        get event_signup_status_path(challenge_event.event_name_slug, challenge_event.event_variation_slug)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("signed_up" => false, "button_text" => "Sign Up")
      end

      it "returns status true and correct button text for standard and challenge events when logged in",
         :aggregate_failures do
        login_as(user)
        create(:event_signup, user: user, event: event)
        get event_signup_status_path(event.event_name_slug, event.event_variation_slug)
        expect(response.parsed_body).to include("signed_up" => true, "button_text" => "Interested")

        create(:event_signup, user: user, event: challenge_event)
        get event_signup_status_path(challenge_event.event_name_slug, challenge_event.event_variation_slug)
        expect(response.parsed_body).to include("signed_up" => true, "button_text" => "Signed Up")
      end
    end

    describe "POST /events/:event_name_slug/:event_variation_slug/signup.json" do
      before { login_as(user) }

      it "creates signup and returns JSON response for standard event" do
        expect do
          post event_signup_path(event.event_name_slug, event.event_variation_slug, format: :json)
        end.to change(EventSignup, :count).by(1)

        expect(response).to have_http_status(:ok)
        json = response.parsed_body
        expect(json["signed_up"]).to be(true)
        expect(json["button_text"]).to eq("Interested")
      end

      it "creates signup and returns JSON response for challenge" do
        expect do
          post event_signup_path(challenge_event.event_name_slug, challenge_event.event_variation_slug, format: :json)
        end.to change(EventSignup, :count).by(1)

        expect(response).to have_http_status(:ok)
        json = response.parsed_body
        expect(json["signed_up"]).to be(true)
        expect(json["button_text"]).to eq("Signed Up")
      end
    end

    describe "DELETE /events/:event_name_slug/:event_variation_slug/signup.json" do
      before { login_as(user) }

      it "deletes signup and returns JSON response for standard event" do
        create(:event_signup, user: user, event: event)
        expect do
          delete event_signup_path(event.event_name_slug, event.event_variation_slug, format: :json)
        end.to change(EventSignup, :count).by(-1)

        expect(response).to have_http_status(:ok)
        json = response.parsed_body
        expect(json["signed_up"]).to be(false)
        expect(json["button_text"]).to eq("I'm Interested")
      end
    end
  end
end
