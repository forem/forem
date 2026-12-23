class LinkedDomain < ApplicationRecord
  enum :manual_setting, {
    not_set: 0,
    ignored: 1,
    basic_spam: 2,
    extreme_spam: 3
  }

  has_many :webpage_references, dependent: :destroy

  validates :host, presence: true

  before_save :apply_manual_setting_limits

  def self.extract_host(url)
    URI.parse(url).host&.downcase.presence
  rescue URI::Error
    nil
  end

  def self.find_or_create_by_url(url)
    host = extract_host(url)
    return if host.blank?

    domain = find_by(host: host) || create_or_find_by(host: host)
    domain.persisted? ? domain : nil
  rescue ActiveRecord::RecordInvalid
    nil
  rescue ActiveRecord::RecordNotUnique
    find_by(host: host)
  end

  def self.find_or_create_ids_by_hosts(hosts)
    unique_hosts = hosts.compact_blank.uniq
    return {} if unique_hosts.empty?

    ids_by_host = where(host: unique_hosts).pluck(:host, :id).to_h
    missing_hosts = unique_hosts - ids_by_host.keys
    return ids_by_host if missing_hosts.empty?

    now = Time.current
    rows = missing_hosts.sort.map { |host| { host: host, created_at: now, updated_at: now } }
    insert_all(rows, unique_by: :host, returning: %i[host id]).each do |row|
      ids_by_host[row["host"]] = row["id"].to_i
    end

    unresolved_hosts = missing_hosts - ids_by_host.keys
    ids_by_host.merge!(where(host: unresolved_hosts).pluck(:host, :id).to_h) if unresolved_hosts.any?

    ids_by_host
  end

  private

  def apply_manual_setting_limits
    return unless net_score

    if ignored?
      self.net_score = 0
    elsif basic_spam?
      self.net_score = [net_score, -2000].min
    elsif extreme_spam?
      self.net_score = [net_score, -10000].min
    end
  end
end
