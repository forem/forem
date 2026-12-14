require "rails_helper"

# Role access to tag edit/update (super admin vs. tag moderator vs. others) and the
# super admin color-prefill path are covered in spec/requests/tags_spec.rb. This
# spec keeps one end-to-end pass through the real edit form as a tag moderator.
RSpec.describe "User updates a tag" do
  let(:tag_moderator) { create(:user, :without_profile, profile_image: nil) }
  let(:uncolored_tag) { create(:tag) }
  let(:colored_tag) { create(:tag, bg_color_hex: "#0000ff") }

  before do
    tag_moderator.add_role(:tag_moderator, uncolored_tag)
    tag_moderator.add_role(:tag_moderator, colored_tag)
    sign_in tag_moderator
  end

  it "defaults uncolored tags to black and keeps existing colors on update", :aggregate_failures do
    visit edit_tag_path(uncolored_tag.name)
    click_on(I18n.t("views.tags.edit.form.submit"))
    expect(uncolored_tag.reload.bg_color_hex).to eq("#000000")

    visit edit_tag_path(colored_tag.name)
    click_on(I18n.t("views.tags.edit.form.submit"))
    expect(colored_tag.reload.bg_color_hex).to eq("#0000ff")
  end
end
