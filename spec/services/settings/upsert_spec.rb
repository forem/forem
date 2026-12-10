require "rails_helper"

RSpec.describe Settings::Upsert, type: :service do
  after do
    RequestStore.clear!
    Settings::General.clear_cache
    Settings::SMTP.clear_cache
  end

  it "persists an empty array when clearing an array setting with a blank string under a subforem",
     :aggregate_failures do
    subforem = create(:subforem, domain: "sub.example.com")
    Settings::General.set_sidebar_tags(%w[discuss watercooler], subforem_id: nil)

    RequestStore.store[:subforem_id] = subforem.id
    expect(Settings::General.sidebar_tags).to eq(%w[discuss watercooler])

    result = described_class.call({ sidebar_tags: "" }, Settings::General)

    expect(result).to be_success
    expect(Settings::General.sidebar_tags).to eq([])

    RequestStore.store[:subforem_id] = nil
    expect(Settings::General.sidebar_tags).to eq(%w[discuss watercooler])
  end

  it "persists an empty array when clearing an array setting with an empty array", :aggregate_failures do
    subforem = create(:subforem, domain: "empty-array.example.com")
    Settings::General.set_sidebar_tags(%w[discuss], subforem_id: nil)

    RequestStore.store[:subforem_id] = subforem.id
    result = described_class.call({ sidebar_tags: [] }, Settings::General)

    expect(result).to be_success
    expect(Settings::General.sidebar_tags).to eq([])
  end

  it "keeps passing nil for blank non-array settings so defaults apply", :aggregate_failures do
    Settings::SMTP.address = "smtp.example.com"
    default_address = ApplicationConfig["SMTP_ADDRESS"].presence

    result = described_class.call({ address: "" }, Settings::SMTP)

    expect(result).to be_success
    expect(Settings::SMTP.address).to eq(default_address)
  end
end
