require "rails_helper"

RSpec.describe "TagAdjustments" do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:user2) { create(:user, :without_profile, profile_image: nil) }
  let(:tag) { create(:tag) }
  let(:tag_adjustment_params) do
    {
      tag_name: tag.name,
      article_id: article.id,
      adjustment_type: "removal"
    }
  end

  describe "POST /tag_adjustments" do
    before do
      user.add_role(:tag_moderator, tag)
      user.add_role(:trusted)
      sign_in user
      post "/tag_adjustments", params: {
        tag_adjustment: tag_adjustment_params,
        article_id: article.id
      }
    end

    context "when an article doesn't use front matter" do
      let(:article) do
        Article.create(
          user: user, title: "something", body_markdown: "blah blah #{rand(100)}",
          tag_list: "#{tag.name}, yoyo, bobo", published: true
        )
      end

      it "removes the tag and keeps the other tags", :aggregate_failures do
        expect(article.reload.tag_list).not_to include(tag.name)
        expect(article.tag_list).to include("yoyo")
      end
    end

    context "when an article uses front matter" do
      let(:article) do
        body = "---\ntitle: Hellohnnnn#{rand(1000)}\npublished: true\ntags: heyheyhey,#{tag.name}\n---\n\nHello"
        create(:article, user: user, body_markdown: body, with_tags: false, with_main_image: false)
      end

      it "removes the tag and keeps the other tags", :aggregate_failures do
        expect(article.reload.tag_list).not_to include(tag.name)
        expect(article.tag_list).to include("heyheyhey")
      end
    end
  end

  describe "POST /tag_adjustments with adjustment_type addition" do
    before do
      tag_adjustment_params[:adjustment_type] = "addition"
      user.add_role(:tag_moderator, tag)
      user.add_role(:trusted)
      sign_in user
      post "/tag_adjustments", params: {
        tag_adjustment: tag_adjustment_params,
        article_id: article.id
      }
    end

    context "when an article doesn't use front matter" do
      let(:article) do
        Article.create(
          user: user, title: "something", body_markdown: "blah blah #{rand(100)}",
          tag_list: "yoyo, bobo", published: true
        )
      end

      it "adds the tag and keeps the other tags", :aggregate_failures do
        expect(article.reload.tag_list).to include(tag.name, "yoyo")
      end
    end

    context "when an article uses front matter" do
      let(:article) do
        body_markdown = "---\ntitle: Hellohnnnn#{rand(1000)}\npublished: true\ntags: heyheyhey\n---\n\nHello"
        create(:article, user: user, body_markdown: body_markdown, with_tags: false, with_main_image: false)
      end

      it "adds the tag and keeps the other tags", :aggregate_failures do
        expect(article.reload.tag_list).to include(tag.name, "heyheyhey")
      end
    end
  end

  describe "DELETE /tag_adjustments/:id" do
    let(:tag_adjustment) { create(:tag_adjustment, article_id: article.id, user: user, tag: tag) }

    before do
      user.add_role(:admin)
      user.add_role(:trusted)
      tag_adjustment
      sign_in user
    end

    context "when an article doesn't use front matter" do
      let(:article) do
        Article.create(user: user, title: "something", body_markdown: "blah blah #{rand(100)}",
                       tag_list: "#{tag.name}, yoyo, bobo", published: true)
      end

      it "adds the tag back in" do
        delete "/tag_adjustments/#{tag_adjustment.id}", params: {
          id: tag_adjustment.id
        }
        expect(article.tag_list).to include tag.name
      end
    end

    context "when an article uses front matter" do
      let(:article) do
        body = "---\ntitle: Hellohnnnn#{rand(1000)}\npublished: true\ntags: heyheyhey,#{tag.name}\n---\n\nHello"
        create(:article, user: user, body_markdown: body, with_tags: false, with_main_image: false)
      end

      it "adds the tag back in" do
        delete "/tag_adjustments/#{tag_adjustment.id}", params: {
          id: tag_adjustment.id
        }
        expect(article.tag_list).to include tag.name
      end
    end
  end

  describe "DELETE /tag_adjustments/:id with adjustment_type addition" do
    let(:tag_adjustment) do
      create(:tag_adjustment, article_id: article.id, user: user, tag: tag, adjustment_type: "addition")
    end

    before do
      user.add_role(:admin)
      user.add_role(:trusted)
      tag_adjustment
      sign_in user
    end

    context "when an article doesn't use front matter" do
      let(:article) do
        Article.create(user: user, title: "something", body_markdown: "blah blah #{rand(100)}", tag_list: "yoyo, bobo",
                       published: true)
      end

      it "removes the added tag" do
        delete "/tag_adjustments/#{tag_adjustment.id}", params: {
          id: tag_adjustment.id
        }
        expect(article.tag_list).not_to include tag.name
      end
    end

    context "when an article uses front matter" do
      let(:article) do
        body_markdown = "---\ntitle: Hellohnnnn#{rand(1000)}\npublished: true\ntags: heyheyhey\n---\n\nHello"
        create(:article, user: user, body_markdown: body_markdown, with_tags: false, with_main_image: false)
      end

      it "removes the added tag" do
        delete "/tag_adjustments/#{tag_adjustment.id}", params: {
          id: tag_adjustment.id
        }
        expect(article.tag_list).not_to include tag.name
      end
    end
  end

  describe "DELETE /tag_adjustments/:id permission scoping" do
    # Exhaustive TagAdjustmentPolicy#destroy? role, suspension, and revocation permutations
    # are covered in spec/policies/tag_adjustment_policy_spec.rb; this block verifies HTTP wiring.
    let(:admin) { create(:user, :without_profile, :admin, profile_image: nil) }
    let(:article) do
      Article.create(
        user: user, title: "something", body_markdown: "blah blah #{rand(100)}",
        tag_list: "#{tag.name}, yoyo, bobo", published: true
      )
    end
    let(:tag_adjustment) do
      create(:tag_adjustment, article: article, user: admin, tag: tag, tag_name: tag.name, adjustment_type: "removal")
    end

    before do
      tag_adjustment
      article.update!(tag_list: "yoyo, bobo")
    end

    it "rejects unauthorized users and preserves the adjustment and article tags", :aggregate_failures do
      user2.add_role(:trusted)
      sign_in user2

      expect { delete "/tag_adjustments/#{tag_adjustment.id}" }.to raise_error(Pundit::NotAuthorizedError)
      expect(TagAdjustment.exists?(tag_adjustment.id)).to be true
      expect(article.reload.tag_list).not_to include(tag.name)
    end

    context "when signed in as a tag moderator removing their own adjustment" do
      let(:tag_adjustment) do
        user2.add_role(:tag_moderator, tag)
        create(:tag_adjustment, article: article, user: user2, tag: tag, tag_name: tag.name, adjustment_type: "removal")
      end

      before do
        user2.add_role(:trusted)
        sign_in user2
      end

      it "destroys the adjustment and restores the tag", :aggregate_failures do
        delete "/tag_adjustments/#{tag_adjustment.id}"

        expect(TagAdjustment.exists?(tag_adjustment.id)).to be false
        expect(article.reload.tag_list).to include(tag.name)
      end
    end

    context "when not signed in" do
      it "redirects HTML requests, returns unauthorized for JSON, and preserves the adjustment", :aggregate_failures do
        delete "/tag_adjustments/#{tag_adjustment.id}"
        expect(response).to redirect_to(new_magic_link_path)
        expect(TagAdjustment.exists?(tag_adjustment.id)).to be true
        expect(article.reload.tag_list).not_to include(tag.name)

        delete "/tag_adjustments/#{tag_adjustment.id}", as: :json
        expect(response).to have_http_status(:unauthorized)
        expect(TagAdjustment.exists?(tag_adjustment.id)).to be true
        expect(article.reload.tag_list).not_to include(tag.name)
      end
    end
  end

  describe "POST /tag_adjustments validation error rendering" do
    let(:admin) { create(:user, :without_profile, :admin, profile_image: nil) }
    let(:other_tag) { create(:tag) }
    let(:article) do
      Article.create(
        user: user, title: "something", body_markdown: "blah blah #{rand(100)}",
        tag_list: "#{tag.name}, #{other_tag.name}, yoyo", published: true
      )
    end
    let!(:own_adjustment) do
      user2.add_role(:tag_moderator, tag)
      create(:tag_adjustment, article: article, user: user2, tag: tag, tag_name: tag.name, adjustment_type: "removal")
    end
    let!(:revoked_adjustment) do
      user2.add_role(:tag_moderator, other_tag)
      adj = create(:tag_adjustment, article: article, user: user2, tag: other_tag, tag_name: other_tag.name,
                                    adjustment_type: "removal")
      user2.remove_role(:tag_moderator, other_tag)
      adj
    end
    let!(:admin_adjustment) do
      create(:tag_adjustment, article: article, user: admin, tag: tag, tag_name: tag.name, adjustment_type: "removal")
    end

    before do
      article.update!(tag_list: "yoyo")
      user2.add_role(:trusted)
      sign_in user2
    end

    it "renders undo forms only for adjustments permitted by TagAdjustmentPolicy", :aggregate_failures do
      post "/tag_adjustments", params: {
        tag_adjustment: {
          tag_name: tag.name,
          article_id: article.id,
          adjustment_type: "removal"
        }
      }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("action=\"/tag_adjustments/#{own_adjustment.id}\"")
      expect(response.body).not_to include("action=\"/tag_adjustments/#{revoked_adjustment.id}\"")
      expect(response.body).not_to include("action=\"/tag_adjustments/#{admin_adjustment.id}\"")
    end
  end
end
