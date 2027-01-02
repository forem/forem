FactoryBot.define do
  factory :article_notice do
    article

    body_markdown { "This post has been updated." }
    placement { "body" }
  end
end
