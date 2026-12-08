# A notification another system (through the admin API) sends to DEV users.
# It is the notifiable of one Notification per recipient, so the sender gets a
# stable id to delete them by.
class ExternalNotification < ApplicationRecord
  MAX_TITLE_LENGTH = 250
  MAX_BODY_MARKDOWN_LENGTH = 1_000

  store_accessor :json_data, :title, :body_markdown

  has_many :notifications, as: :notifiable, inverse_of: :notifiable, dependent: :delete_all

  validates :title, presence: true, length: { maximum: MAX_TITLE_LENGTH }
  validates :body_markdown, presence: true, length: { maximum: MAX_BODY_MARKDOWN_LENGTH }

  def processed_html
    MarkdownProcessor::Parser.new(body_markdown).evaluate_markdown.to_s
  end
end
