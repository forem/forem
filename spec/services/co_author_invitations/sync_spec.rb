require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe CoAuthorInvitations::Sync, type: :service do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:follower, refind: true) { create_follower }
  let_it_be(:other_follower, refind: true) { create_follower }

  def create_follower
    create(:user, :without_profile, profile_image: nil).tap { |user| user.follow(author) }
  end

  def sync(invitee_ids, for_article: article)
    described_class.new(for_article, invitee_ids).tap do |sync|
      sync.apply if sync.prepare && for_article.save
    end
  end

  it "creates a pending invitation for each new invitee" do
    sync([follower.id, other_follower.id.to_s])

    expect(article.co_author_invitations.pending.pluck(:user_id)).to contain_exactly(follower.id, other_follower.id)
  end

  it "works for an article that is saved in between #prepare and #apply" do
    other_follower # Keep an eligible follower outside the submitted list.
    new_article = build(:article, user: author, with_tags: false, with_main_image: false)

    sync([follower.id], for_article: new_article)

    expect(new_article.co_author_invitations.pluck(:user_id)).to eq([follower.id])
  end

  it "leaves existing invitations alone" do
    invitation = create(:co_author_invitation, article: article, user: follower)

    expect { sync([follower.id]) }.not_to change { invitation.reload.updated_at }
  end

  it "withdraws a pending invitation dropped from the list" do
    invitation = create(:co_author_invitation, article: article, user: follower)

    sync([])

    expect(CoAuthorInvitation.exists?(invitation.id)).to be(false)
  end

  it "withdraws an accepted invitation and its co-author credit", :aggregate_failures do
    invitation = create(:co_author_invitation, :accepted, article: article, user: follower)
    article.reload

    sync([])

    expect(CoAuthorInvitation.exists?(invitation.id)).to be(false)
    expect(article.reload.co_author_ids).to eq([])
  end

  it "keeps declined invitations so they can't be re-sent" do
    invitation = create(:co_author_invitation, :declined, article: article, user: follower)

    sync([])

    expect(invitation.reload).to be_declined
  end

  it "can swap a co-author when the list is already at the limit" do
    invitees = create_list(:user, CoAuthorInvitation::MAX_PER_ARTICLE, :without_profile, profile_image: nil)
    invitees.each { |invitee| create(:co_author_invitation, article: article, user: invitee) }

    sync(invitees.drop(1).map(&:id) + [follower.id])

    expect(article.co_author_invitations.pluck(:user_id)).to contain_exactly(*invitees.drop(1).map(&:id), follower.id)
  end

  context "when the invitee responds between #prepare and #apply" do
    let!(:invitation) { create(:co_author_invitation, article: article, user: follower) }

    def withdraw_while
      result = described_class.new(article, [])
      result.prepare
      yield CoAuthorInvitation.find(invitation.id)
      article.save
      result.apply
    end

    it "still removes the credit of someone who just accepted", :aggregate_failures do
      withdraw_while { |fresh_invitation| CoAuthorInvitations::Accept.call(fresh_invitation) }

      expect(CoAuthorInvitation.exists?(invitation.id)).to be(false)
      expect(article.reload.co_author_ids).to eq([])
    end

    it "keeps the invitation of someone who just declined" do
      withdraw_while { |fresh_invitation| CoAuthorInvitations::Decline.call(fresh_invitation) }

      expect(invitation.reload).to be_declined
    end

    it "preserves the credit of a kept invitee who accepted while another co-author was being withdrawn",
       :aggregate_failures do
      kept_invitation = create(:co_author_invitation, article: article, user: other_follower)
      invitation.update!(status: :accepted, responded_at: Time.current)
      article.update!(co_author_ids: [follower.id])

      result = described_class.new(article, [other_follower.id])
      expect(result.prepare).to be(true)

      CoAuthorInvitations::Accept.call(CoAuthorInvitation.find(kept_invitation.id))
      article.title = "Updated title while saving"
      article.save!
      result.apply

      expect(CoAuthorInvitation.exists?(invitation.id)).to be(false)
      expect(kept_invitation.reload).to be_accepted
      expect(article.reload.co_author_ids).to eq([other_follower.id])
    end
  end

  describe "#prepare" do
    let(:stranger) { create(:user, :without_profile, profile_image: nil) }

    it "rejects users who don't follow the author", :aggregate_failures do
      follower # The author has a follower, but the invitee is a different user.
      result = described_class.new(article, [stranger.id])

      expect(result.prepare).to be(false)
      expect(result.errors).to include(a_string_including("@#{stranger.username} needs to follow you"))
    end

    it "rejects re-inviting someone who declined", :aggregate_failures do
      create(:co_author_invitation, :declined, article: article, user: follower)
      result = described_class.new(article, [follower.id])

      expect(result.prepare).to be(false)
      expect(result.errors).to include("@#{follower.username} declined your invitation to co-author this post.")
    end

    it "rejects more than the maximum number of invitees", :aggregate_failures do
      limit = CoAuthorInvitation::MAX_PER_ARTICLE
      invitees = [follower, other_follower] + Array.new(limit - 1) { create_follower }
      result = described_class.new(article, invitees.map(&:id))

      expect(result.prepare).to be(false)
      expect(result.errors).to eq([I18n.t("models.co_author_invitation.too_many", count: limit)])
    end

    it "rejects new invitations on an organization post", :aggregate_failures do
      article.organization = create(:organization)
      result = described_class.new(article, [follower.id])

      expect(result.prepare).to be(false)
      expect(result.errors).to include("Co-author invitations are only available on personal posts.")
    end

    it "rejects keeping existing invitations on an organization post", :aggregate_failures do
      create(:co_author_invitation, article: article, user: follower)
      article.organization = create(:organization)
      result = described_class.new(article, [follower.id])

      expect(result.prepare).to be(false)
      expect(result.errors).to include("Co-author invitations are only available on personal posts.")
    end

    it "does not touch the database when the list is invalid", :aggregate_failures do
      invitation = create(:co_author_invitation, :accepted, article: article, user: follower)
      article.reload
      result = described_class.new(article, [stranger.id])

      expect(result.prepare).to be(false)
      expect(article.co_author_ids).to eq([follower.id])
      expect(CoAuthorInvitation.exists?(invitation.id)).to be(true)
    end
  end
end
