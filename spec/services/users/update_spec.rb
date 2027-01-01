require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::Update, type: :service do
  def sidekiq_assert_resave_article_worker(user, &block)
    sidekiq_assert_enqueued_with(
      job: Users::ResaveArticlesWorker,
      args: [user.id],
      queue: "medium_priority",
      &block
    )
  end

  let_it_be(:profile, refind: true) do
    RequestStore.clear!
    create(:profile, data: { test_field: "maybe", removed: "Bla" })
  end
  let(:user) { profile.user }

  it "automatically creates a profile for a user if it does not exist" do
    user = create(:user, _skip_creating_profile: true, profile_image: nil)

    expect(user.profile).to be_nil

    described_class.call user, profile: { location: "Over here" }

    expect(user.profile).to be_a Profile
  end

  it "correctly typecasts new attributes", :aggregate_failures do
    described_class.call(user, profile: { location: 123 })
    expect(user.profile.location).to eq "123"
  end

  it "removes old attributes from the profile while preserving social_image" do
    profile.update_column(:data, profile.data.merge("social_image" => "https://example.com/user_og.png"))

    expect do
      described_class.call(user, profile: {})
    end.to change { profile.data.key?("removed") }.to(false)

    expect(profile.reload.social_image).to eq("https://example.com/user_og.png")
  end

  it "propagates changes to user", :aggregate_failures do
    new_name = "Sloan Doe"
    described_class.call(user, profile: {}, user: { name: new_name })
    expect(profile.user.name).to eq new_name
  end

  it "updates the profile_updated_at column" do
    create(:profile_field, label: "Test field")
    attribute_name = ProfileField.find_by(label: "Test field").attribute_name
    expect do
      described_class.call(user, profile: { attribute_name => "false" })
    end.to change { user.reload.profile_updated_at }
  end

  it "returns an error if Profile image is too large" do
    stub_const("ProfileImageUploader::MAX_FILE_SIZE", 2.megabytes)
    profile_image = fixture_file_upload("large_profile_img.jpg", "image/jpeg")
    service = described_class.call(user, profile: {}, user: { profile_image: profile_image })

    expect(service.success?).to be false
    expect(service.errors_as_sentence).to eq "Profile image File size should be less than 2 MB"
  end

  it "returns an error if Profile image is not a file" do
    profile_image = "A String"
    service = described_class.call(user, profile: {}, user: { profile_image: profile_image })

    expect(service.success?).to be false
    expect(service.errors_as_sentence).to eq "invalid file type. Please upload a valid image."
  end

  it "returns an error if Profile image file name is too long" do
    profile_image = fixture_file_upload("800x600.png", "image/png")
    allow(profile_image).to receive(:original_filename).and_return("#{'a_very_long_filename' * 15}.png")
    service = described_class.call(user, profile: {}, user: { profile_image: profile_image })

    expect(service.success?).to be false
    expect(service.errors_as_sentence).to eq "filename too long - the max is 250 characters."
  end

  describe "removing the profile image" do
    it "clears the profile image" do
      expect(user.profile_image_url).to be_present

      service = described_class.call(user, profile: {}, user: { remove_profile_image: "1" })

      expect(service.success?).to be true
      expect(user.reload.profile_image_url).to be_blank
    end

    it "falls back to the default avatar once removed" do
      described_class.call(user, profile: {}, user: { remove_profile_image: "1" })

      expect(user.reload.profile_image_url_for(length: 90)).to include(Images::Profile::BACKUP_LINK)
    end

    it "does nothing when the checkbox is left unchecked" do
      expect do
        described_class.call(user, profile: {}, user: { remove_profile_image: "0" })
      end.not_to change { user.reload.profile_image_url }
    end

    it "succeeds for a user that has no profile image" do
      user = create(:user, profile_image: nil)

      service = described_class.call(user, profile: {}, user: { remove_profile_image: "1" })

      expect(service.success?).to be true
      expect(user.reload.profile_image_url).to be_blank
    end

    it "keeps a newly uploaded image when removal is also requested" do
      profile_image = fixture_file_upload("800x600.png", "image/png")

      service = described_class.call(
        user,
        profile: {},
        user: { profile_image: profile_image, remove_profile_image: "1" },
      )

      expect(service.success?).to be true
      expect(user.reload.profile_image_url).to be_present
    end
  end

  context "when changing username" do
    let(:new_username) { "#{user.username}_changed" }

    it "sets old_username and old_old_username when username was changed" do
      old_username = user.username
      old_old_username = user.old_username
      described_class.call(user, user: { username: new_username })
      user.reload
      expect(user.username).to eq(new_username)
      expect(user.old_username).to eq(old_username)
      expect(user.old_old_username).to eq(old_old_username)
    end

    it "does not overwrite old_username or old_old_username when updating profile without username" do
      original_username = user.username
      described_class.call(user, user: { username: new_username })
      described_class.call(user, profile: { location: "Elsewhere" })
      user.reload
      expect(user.username).to eq(new_username)
      expect(user.old_username).to eq(original_username)
      expect(user.old_old_username).to be_nil
    end

    it "does not set old_old_username to current username when reverting username A -> B -> A" do
      original_username = user.username
      described_class.call(user, user: { username: new_username })
      described_class.call(user.reload, user: { username: original_username })
      user.reload
      expect(user.username).to eq(original_username)
      expect(user.old_username).to eq(new_username)
      expect(user.old_old_username).to be_nil
    end

    it "changes user's articles path" do
      article = create(:article, user: user, with_tags: false, with_main_image: false)
      old_path = article.path
      sidekiq_perform_enqueued_jobs(only: Users::ResaveArticlesWorker) do
        described_class.call(user, user: { username: new_username })
      end
      article.reload
      expect(article.path).not_to eq(old_path)
      expect(article.path).to eq("/#{new_username}/#{article.slug}")
    end

    # testing against gsub'ing username
    it "sets the correct article path when its slug contains username" do
      article = create(:article, user: user, slug: "#{user.username}-hello", with_tags: false, with_main_image: false)
      old_path = article.path
      sidekiq_perform_enqueued_jobs(only: Users::ResaveArticlesWorker) do
        described_class.call(user, user: { username: new_username })
      end
      article.reload
      expect(article.path).not_to eq(old_path)
      expect(article.path).to eq("/#{new_username}/#{article.slug}")
    end
  end

  context "when conditionally resaving articles" do
    let_it_be(:suspended_user, refind: true) { create(:user, :suspended, profile_image: nil) }
    it "enqueues resave articles job when changing username" do
      sidekiq_assert_resave_article_worker(user) do
        described_class.call(user, user: { username: "#{user.username}_changed" })
      end
    end

    it "enqueues notification path update job when changing username" do
      sidekiq_assert_enqueued_with(
        job: Notifications::UpdateJsonDataForUserWorker,
        args: [user.id],
        queue: "low_priority",
      ) do
        described_class.call(user, user: { username: "#{user.username}_changed" })
      end
    end

    it "does not enqueue notification path update job for a suspended user" do
      suspended_user = create(:user, :suspended)

      expect do
        described_class.call(suspended_user, user: { username: "#{suspended_user.username}_changed" })
      end.not_to change(Notifications::UpdateJsonDataForUserWorker.jobs, :size)
    end

    it "does not enqueue notification path update job when changing non-username fields" do
      expect do
        described_class.call(user, user: { name: "#{user.name} changed" })
      end.not_to change(Notifications::UpdateJsonDataForUserWorker.jobs, :size)
    end

    it "enqueues resave articles job when changing profile_image" do
      profile_image = fixture_file_upload("800x600.jpg")

      sidekiq_assert_resave_article_worker(user) do
        described_class.call(user, user: { profile_image: profile_image })
      end
    end

    it "enqueues resave articles job when changing name" do
      sidekiq_assert_resave_article_worker(user) do
        described_class.call(user, user: { name: "#{user.name} changed" })
      end
    end

    it "enqueues resave articles job when changing summary" do
      sidekiq_assert_resave_article_worker(user) do
        described_class.call(user, profile: { summary: "#{user.profile.summary} changed" })
      end
    end

    it "enqueues resave articles job when changing bg_color_hex" do
      sidekiq_assert_resave_article_worker(user) do
        described_class.call(user, user_settings: { brand_color1: "#12345F" })
      end
    end

    Authentication::Providers.username_fields.each do |username_field|
      it "enqueues resave articles job when changing #{username_field}" do
        sidekiq_assert_resave_article_worker(user) do
          described_class.call(user, user: { username_field => "greatnewusername" })
        end
      end

      it "doesn't enqueue resave articles job when changing #{username_field} for a suspended user" do
        expect do
          described_class.call(suspended_user, user: { username_field => "greatnewusername" })
        end.not_to change(Users::ResaveArticlesWorker.jobs, :size)
      end
    end
  end
end
