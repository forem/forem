FactoryBot.define do
  factory :rating_vote do
    user
    article
    group { "experience_level" }
    rating { rand(1.0..8.0) }
  end
end
