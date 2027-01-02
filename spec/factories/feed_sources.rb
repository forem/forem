FactoryBot.define do
  factory :feed_source, class: "Feeds::Source" do
    user
    sequence(:feed_url) { |n| "https://example.com/feed#{n}.xml" }
    status { :healthy }

    trait :with_organization do
      organization
      before(:create) do |source|
        if source.user_id.present? && source.organization_id.present? &&
            !OrganizationMembership.exists?(user_id: source.user_id, organization_id: source.organization_id)
          create(:organization_membership, user_id: source.user_id, organization_id: source.organization_id,
                                           type_of_user: "admin")
        end
      end
    end

    trait :with_author do
      with_organization
      author factory: :user
      before(:create) do |source|
        if source.author_user_id.present? && source.organization_id.present? &&
            !OrganizationMembership.exists?(user_id: source.author_user_id, organization_id: source.organization_id)
          create(:organization_membership, user_id: source.author_user_id, organization_id: source.organization_id,
                                           type_of_user: "member")
        end
      end
    end

    trait :degraded do
      status { :degraded }
      consecutive_failures { 2 }
    end

    trait :failing do
      status { :failing }
      consecutive_failures { 5 }
    end

    trait :inactive do
      status { :inactive }
    end
  end
end
