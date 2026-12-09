FactoryBot.define do
  factory :article_notice do
    association :article, strategy: :create

    body_markdown { "This post has been updated." }
    placement { "body" }
  end
end
