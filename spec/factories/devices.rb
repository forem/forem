FactoryBot.define do
  factory :device do
    user
    consumer_app
    sequence(:token) { |n| "unique_token_#{n}" }
    platform { :ios }
  end
end
