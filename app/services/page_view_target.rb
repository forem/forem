# Finds the record a page is about, which page views are attributed to, from the instance
# variables its controller assigned. Shared by the HTML layout and Markdown renditions.
class PageViewTarget
  CANDIDATES = %i[@article @podcast_episode @episode @page @organization @feed_config].freeze

  def self.for(owner)
    CANDIDATES.each do |name|
      candidate = owner.instance_variable_get(name)
      record = candidate.respond_to?(:object) ? candidate.object : candidate
      return record if record.respond_to?(:persisted?) && record.persisted?
    end
    nil
  end
end
