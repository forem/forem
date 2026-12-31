require "rails_helper"

RSpec.describe AudienceSegmentRefreshAllWorker, type: :worker do
  let(:worker) { subject }

  include_examples "#enqueues_on_correct_queue", "low_priority"

  it "queues up the jobs correctly" do
    approved_and_published_ad = create(
      :billboard,
      approved: true,
      published: true,
      organization: nil,
      audience_segment: create(:audience_segment),
    )
    create(:billboard, approved: false, published: true, organization: nil,
                       audience_segment: create(:audience_segment))
    create(:billboard, approved: true, published: false, organization: nil,
                       audience_segment: create(:audience_segment))
    create(:billboard, approved: false, published: false, organization: nil,
                       audience_segment: create(:audience_segment))
    create(:billboard,
           approved: true,
           published: true,
           organization: nil,
           audience_segment: approved_and_published_ad.audience_segment)

    expect do
      worker.perform
    end.to change(AudienceSegmentRefreshWorker.jobs, :size).by(1)
    expect(AudienceSegmentRefreshWorker.jobs.last["args"]).to eq([approved_and_published_ad.audience_segment.id])
  end
end
