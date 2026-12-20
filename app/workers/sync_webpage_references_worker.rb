class SyncWebpageReferencesWorker
  include Sidekiq::Job
  sidekiq_options queue: :low_priority, lock: :until_executing, on_conflict: :replace

  def perform(record_class_name, record_id)
    record_class = record_class_name.safe_constantize
    return unless record_class

    record = record_class.find_by(id: record_id)
    return unless record

    urls = WebpageExtractor.extract(record)

    previous_domain_ids = record.webpage_references.pluck(:linked_domain_id)
    url_hosts = urls.filter_map { |url| (host = LinkedDomain.extract_host(url)) && [url, host] }
    domain_ids_by_host = LinkedDomain.find_or_create_ids_by_hosts(url_hosts.map(&:last))
    references_to_insert = build_references(record_class_name, record.id, url_hosts, domain_ids_by_host)

    WebpageReference.transaction do
      # 1. Clear out existing references for this record
      record.webpage_references.delete_all

      # 2. Process and insert new references
      WebpageReference.insert_all(references_to_insert) if references_to_insert.any?
    end

    # Trigger score update for the domains involved
    domain_ids_to_update = (previous_domain_ids + domain_ids_by_host.values).uniq

    domain_ids_to_update.each do |domain_id|
      LinkedDomains::UpdateScoreWorker.perform_async(domain_id)
    end
  end

  private

  def build_references(record_class_name, record_id, url_hosts, domain_ids_by_host)
    return [] if url_hosts.empty?

    now = Time.current
    url_hosts.filter_map do |url, host|
      domain_id = domain_ids_by_host[host]
      next unless domain_id

      { record_type: record_class_name, record_id: record_id, linked_domain_id: domain_id,
        url: url, created_at: now, updated_at: now }
    end
  end
end
