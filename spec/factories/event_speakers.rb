FactoryBot.define do
  factory :event_speaker do
    event
    display_name { Faker::Name.name }
    position { 0 }
    status { :unclaimed }
  end
end
