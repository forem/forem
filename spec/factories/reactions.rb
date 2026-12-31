FactoryBot.define do
  factory :reaction do
    user
    reactable factory: :article
    category { "like" }
  end

  factory :reading_reaction, class: "Reaction" do
    user
    reactable factory: :article
    category { "readinglist" }
  end

  factory :thumbsdown_reaction, class: "Reaction" do
    user
    reactable factory: :article
    category { "thumbsdown" }

    trait :user do
      reactable factory: :user
    end
  end

  factory :vomit_reaction, class: "Reaction" do
    user factory: %i[user trusted]
    reactable factory: :article
    category { "vomit" }

    trait :user do
      reactable factory: :user
    end

    trait :comment do
      reactable factory: :comment
    end
  end
end
