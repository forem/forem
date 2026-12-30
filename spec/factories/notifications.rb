FactoryBot.define do
  factory :notification do
    # Organization inboxes require a nil user_id. attributes_for can run
    # before Active Record defines the organization_id reader.
    user do
      unless (respond_to?(:user_id) && user_id) ||
          (respond_to?(:organization_id) && organization_id) ||
          organization
        association(:user)
      end
    end

    notifiable factory: :article
  end
end
