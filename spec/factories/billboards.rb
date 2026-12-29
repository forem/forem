FactoryBot.define do
  factory :billboard, class: "Billboard", aliases: %i[display_ad] do
    placement_area { "sidebar_left" }
    sequence(:body_markdown) { |n| "Hello _hey_ Hey hey #{n}" }
    # Only community billboards require an organization. attributes_for can run
    # before Active Record defines the type_of reader.
    organization do
      if respond_to?(:type_of) && (type_of.to_s == "community" || type_of == Billboard.type_ofs[:community])
        association(:organization)
      end
    end
    priority { false }
    weight { 1.0 }
  end
end
