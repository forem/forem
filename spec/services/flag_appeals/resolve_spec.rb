require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe FlagAppeals::Resolve do
  before_all { RequestStore.clear! }

  def insert_user(prefix, role: nil)
    now = Time.current
    t = SecureRandom.hex(4)
    row = { name: "User #{t}", username: "#{prefix}_#{t}", email: "#{prefix}_#{t}@example.com",
            registered: true, registered_at: now, created_at: now, updated_at: now }
    User.find(User.insert_all!([row], returning: %i[id]).rows.first.first).tap { |u| u.add_role(role) if role }
  end

  def insert_article(owner:, published: true, automod_label: "no_moderation_label", marked_as_spam_at: nil)
    now = Time.current
    t = SecureRandom.hex(4)
    row = { user_id: owner.id, title: "Article #{t}", slug: "article-#{t}", published: published, published_at: now,
            automod_label: automod_label, marked_as_spam_at: marked_as_spam_at, created_at: now, updated_at: now }
    Article.find(Article.insert_all!([row], returning: %i[id]).rows.first.first)
  end

  def insert_vomit(reactor:, reactable:, status: "valid")
    now = Time.current
    Reaction.insert_all!([{ user_id: reactor.id, reactable_id: reactable.id, reactable_type: reactable.class.name,
                            category: "vomit", status: status, points: -100.0, created_at: now, updated_at: now }])
  end

  def auto_flagged_appeal(slug: "automatic_spam", owner: insert_user("flagged", role: :spam),
                          appealable: owner, data: {})
    AuditLog.create!(user_id: mascot.id, category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY,
                     slug: slug, data: { "target_user_id" => owner.id }.merge(data))
    create(:flag_appeal, user: owner, appealable: appealable)
  end

  def resolve(target, actor: bot, resolution: "approve")
    described_class.call(actor: actor, id: target.is_a?(FlagAppeal) ? target.id : target,
                         resolution: resolution, audit_channel: nil, enforce_rate_limit: false)
  end

  def expect_refused(appeal, reason:, resolution: "approve")
    expect(resolve(appeal, resolution: resolution)).to have_attributes(
      status: :unprocessable_entity, error: described_class::RESTRICTED_ERROR,
      restricted?: true, changed?: false, reason: reason
    )
    expect(appeal.reload.open?).to be(true)
  end

  let_it_be(:mascot, refind: true) { insert_user("mascot") }
  let_it_be(:admin, refind: true) { insert_user("admin", role: :admin) }
  let_it_be(:trusted_mod, refind: true) { insert_user("trusted", role: :trusted) }
  let_it_be(:bot, refind: true) do
    insert_user("bot").tap do |u|
      u.add_role(:single_resource_admin, FlagAppeal)
      SubPermissions.update_grant(user: u, resource_type: "FlagAppeal",
                                  sub_permissions: SubPermissions.build(allow: %w[approve reject]))
    end
  end

  before { allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id) }

  it "approves clean auto-flagged appeals, enforces all human-ban/flag floors, and allows admin override",
     :aggregate_failures do
    auto_appeal = auto_flagged_appeal
    expect(resolve(auto_appeal)).to have_attributes(status: :ok, restricted?: true, changed?: true)
    expect(auto_appeal.reload.approved?).to be(true)
    expect(auto_appeal.user.reload.spam?).to be(false)

    banned = insert_user("banned", role: :suspended)
    human_ban = create(:flag_appeal, user: banned, appealable: banned)
    spammer_noted = auto_flagged_appeal
    Note.create!(author_id: admin.id, noteable: spammer_noted.user, reason: "Spammer", content: "Confirmed spammer")
    human_vomit = auto_flagged_appeal
    insert_vomit(reactor: trusted_mod, reactable: human_vomit.user)
    confirmed_vomit = auto_flagged_appeal
    insert_vomit(reactor: mascot, reactable: insert_article(owner: confirmed_vomit.user), status: "confirmed")
    human_art_vomit = auto_flagged_appeal
    insert_vomit(reactor: trusted_mod, reactable: insert_article(owner: human_art_vomit.user), status: "valid")
    spam_owner = insert_user("spam_art")
    spam_art = insert_article(owner: spam_owner, published: false, automod_label: "clear_and_obvious_spam",
                              marked_as_spam_at: Time.current)
    spam_marked_art = auto_flagged_appeal(slug: "automatic_suspended", owner: spam_owner, appealable: spam_art,
                                          data: { "unpublished_article_ids" => [spam_art.id] })
    spam_marked_user = auto_flagged_appeal
    insert_article(owner: spam_marked_user.user, published: false, marked_as_spam_at: Time.current)
    [human_ban, spammer_noted, human_vomit, confirmed_vomit, human_art_vomit,
     spam_marked_art, spam_marked_user].each { |a| expect_refused(a, reason: :not_auto_approvable) }

    expect(resolve(human_ban, actor: admin)).to have_attributes(status: :ok, restricted?: false, changed?: true)
    expect(human_ban.reload.approved?).to be(true)
    self_appeal = create(:flag_appeal, user: bot,
                                       appealable: insert_article(owner: bot, automod_label: "clear_and_obvious_spam"))
    %w[approve reject].each { |res| expect_refused(self_appeal, reason: :self_appeal, resolution: res) }
    expect(resolve(self_appeal, resolution: "invalid"))
      .to have_attributes(status: :unprocessable_entity, error: "Invalid resolution", changed?: false)
    expect { resolve("99999999999999999999999999999", resolution: "reject") }
      .to raise_error(ActiveRecord::RecordNotFound)
  end
end
