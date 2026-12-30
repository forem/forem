FactoryBot.define do
  factory :profile_pin do
    profile factory: :user
    # attributes_for can run before Active Record defines the profile_type/pinnable_id readers.
    pinnable do
      unless (respond_to?(:pinnable_id) && pinnable_id) ||
          (respond_to?(:profile_type) && profile_type == "Organization") ||
          profile.is_a?(Organization)
        association(:article, user: profile)
      end
    end

    trait :for_organization do
      profile factory: :organization
      pinnable do
        association(:article, organization: profile) unless respond_to?(:pinnable_id) && pinnable_id
      end
    end
  end
end
