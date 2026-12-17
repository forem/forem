FactoryBot.define do
  factory :notification do
    # Organization inboxes require a nil user_id. attributes_for can run
    # before Active Record defines the organization_id reader.
    user do
      association(:user, strategy: :create) unless (respond_to?(:organization_id) && organization_id) || organization
    end

    notifiable factory: :article, strategy: :create
  end
end
