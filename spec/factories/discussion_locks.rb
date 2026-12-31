FactoryBot.define do
  factory :discussion_lock do
    article
    locking_user factory: :user

    reason { "This post has too many off-topic comments" }
    notes  { "Private notes" }
  end
end
