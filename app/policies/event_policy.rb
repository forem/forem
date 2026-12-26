# Bespoke Event sub-permissions (see SubPermissions).
#
# Unrestricted Event resource admins (sub_permissions IS NULL) and global Admins/Super Admins
# retain full access to all event functionality.
#
# Restricted Event resource admins (sub_permissions is configured) have a draft-safe baseline:
# they can view events (including drafts), create and edit unpublished draft events (including
# draft markdown/showcase pages and draft-to-draft hierarchy), fork events as drafts, and take
# live events down by unpublishing them (published: false with no other edits).
#
# High-impact capabilities require explicit clauses:
# - publish: publish events, edit already-published events, and mutate pages or hierarchy on
#   published events
# - delete: permanently destroy events
# - elevate: enable elevated or priority_elevation (homepage sidebar placement)
# - broadcast: enable/change broadcast_config, edit events with an active broadcast_config
#   (which regenerates auto-approved site-wide billboards), enable manual_broadcast_end, and
#   trigger end_broadcast
# - manage_embed_pages: create/update/delete/preview sandboxed embed_html event pages and
#   configure legacy Page delegation (delegate_to_page / page_id)
# - view_signups: inspect event signup / attendee lists in Admin and via API
class EventPolicy < ApplicationPolicy
  TAKE_DOWN_ATTRIBUTES = %w[published].freeze
  BROADCAST_TAKEDOWN_ATTRIBUTES = %w[published broadcast_config manual_broadcast_end].freeze

  # Computes whether inline parent_event_ids / sub_event_ids / sub_event_memberships params
  # actually change hierarchy edges or touch any published parent event.
  def self.hierarchy_context_for(event, parent_ids: nil, child_entries: nil, membership_params: nil)
    membership_params ||= Events::MembershipParams.new(parent_ids: parent_ids, child_entries: child_entries)
    parents_changed, mutates_published_parents = analyze_parent_changes(event, membership_params.parent_ids)
    children_changed = !membership_params.valid? || analyze_child_changes(event, membership_params.child_entries)

    {
      hierarchy_changed: parents_changed || children_changed,
      mutates_published_parents: mutates_published_parents
    }
  end

  def self.analyze_parent_changes(event, parent_ids)
    return [false, false] if parent_ids.nil?

    existing_ids = event.persisted? ? event.parent_event_memberships.pluck(:parent_event_id).uniq.sort : []
    parsed_ids = parent_ids.sort
    parents_changed = parsed_ids != existing_ids

    changed_ids = (parsed_ids - existing_ids) | (existing_ids - parsed_ids)
    mutates_published = changed_ids.any? && Event.published.exists?(id: changed_ids)
    [parents_changed, mutates_published]
  end
  private_class_method :analyze_parent_changes

  def self.analyze_child_changes(event, child_entries)
    return false if child_entries.nil?

    existing_signature = existing_children_signature(event)
    requested_signature = build_requested_children_signature(child_entries, event)
    requested_signature != existing_signature
  end
  private_class_method :analyze_child_changes

  def self.existing_children_signature(event)
    return [] unless event.persisted?

    entries = event.child_event_memberships.map do |membership|
      [membership.child_event_id, membership.position, membership.role.presence, membership.featured]
    end
    entries.sort_by { |child_id, pos, _role, _feat| [pos, child_id] }
  end
  private_class_method :existing_children_signature

  def self.build_requested_children_signature(child_entries, event)
    existing_by_child_id = if event.persisted?
                             event.child_event_memberships.index_by(&:child_event_id)
                           else
                             {}
                           end
    signature = child_entries.map do |entry|
      child_id = entry[:child_event_id]
      existing = existing_by_child_id[child_id]
      role = entry.key?(:role) ? entry[:role].to_s.squish.presence : existing&.role.presence
      featured = entry.key?(:featured) ? entry[:featured] : existing&.featured || false
      [child_id, entry[:position], role, featured]
    end
    signature.sort_by { |child_id, pos, _role, _feat| [pos, child_id] }
  end
  private_class_method :build_requested_children_signature

  def index?
    true
  end

  def show?
    record.published? || admin_access?
  end

  def create?
    admin_access?
  end

  def update?
    create?
  end

  def destroy?
    create?
  end

  def end_broadcast?
    create?
  end

  def fork?
    create?
  end

  def signups?
    create?
  end

  def billboards?
    create?
  end

  def reorder?
    create?
  end

  def preview?
    create?
  end

  def can_publish?
    allows?("publish")
  end

  def can_delete?
    allows?("delete")
  end

  def can_elevate?
    allows?("elevate")
  end

  def can_broadcast?
    allows?("broadcast")
  end

  def can_manage_embed_pages?
    allows?("manage_embed_pages")
  end

  def can_view_signups?
    allows?("view_signups")
  end

  def save?(**context)
    missing_sub_permissions(:save, **context).empty?
  end

  def missing_sub_permissions(action, **context)
    required_sub_permissions(action, **context).uniq.reject { |clause| allows?(clause) }
  end

  class Scope < Scope
    def resolve
      if user&.administrative_access_to?(resource: Event)
        scope.all
      else
        scope.published
      end
    end
  end

  private

  def admin_access?
    user&.administrative_access_to?(resource: Event) || false
  end

  def allows?(clause)
    return false unless user

    target = record.is_a?(Event) && record.persisted? ? record : Event
    user.sub_permission?(resource: target, clause: clause)
  end

  def required_sub_permissions(action, **context)
    case action
    when :destroy
      %w[delete]
    when :end_broadcast
      %w[broadcast]
    when :view_signups
      %w[view_signups]
    when :preview_embed_html
      %w[manage_embed_pages]
    when :manage_membership
      required_for_membership
    when :manage_page
      required_for_page(page: context[:page], embed_html: context[:embed_html])
    when :save
      required_for_save(
        hierarchy_changed: context.fetch(:hierarchy_changed, false),
        mutates_published_parents: context.fetch(:mutates_published_parents, false),
        speakers_changed: context.fetch(:speakers_changed, false),
      )
    else
      raise ArgumentError, "unknown EventPolicy action: #{action}"
    end
  end

  def required_for_membership
    clauses = []
    clauses << "publish" if record.is_a?(Event) && record.published?
    clauses
  end

  def required_for_page(page: nil, embed_html: false)
    clauses = []
    clauses << "manage_embed_pages" if embed_html || page&.embed_html?
    clauses << "publish" if record.is_a?(Event) && record.published?
    clauses
  end

  def required_for_save(hierarchy_changed:, mutates_published_parents:, speakers_changed: false)
    clauses = []
    if turns_on?(:published) ||
        modifies_published_event?(hierarchy_changed: hierarchy_changed, speakers_changed: speakers_changed) ||
        mutates_published_parents
      clauses << "publish"
    end
    clauses << "elevate" if turns_on?(:elevated) || turns_on?(:priority_elevation)
    if enables_or_changes_broadcast_config? ||
        turns_on?(:manual_broadcast_end) ||
        modifies_active_broadcast_event?(hierarchy_changed: hierarchy_changed, speakers_changed: speakers_changed)
      clauses << "broadcast"
    end
    clauses << "manage_embed_pages" if turns_on?(:delegate_to_page) || sets_or_changes_page_id?
    clauses
  end

  def turns_on?(attribute)
    record.public_send(attribute) == true &&
      (record.new_record? || record.attribute_in_database(attribute) != true)
  end

  def published_in_database?
    record.persisted? && record.attribute_in_database(:published) == true
  end

  def modifies_published_event?(hierarchy_changed:, speakers_changed: false)
    return false unless published_in_database?

    any_non_takedown_change?(
      excluding: TAKE_DOWN_ATTRIBUTES,
      hierarchy_changed: hierarchy_changed,
      speakers_changed: speakers_changed,
    )
  end

  def enables_or_changes_broadcast_config?
    current = normalized_broadcast_config(record.broadcast_config)
    return false if current == "no_broadcast"
    return true if record.new_record?

    normalized_broadcast_config(record.attribute_in_database(:broadcast_config)) != current
  end

  def modifies_active_broadcast_event?(hierarchy_changed:, speakers_changed: false)
    return false unless record.persisted?

    db_config = normalized_broadcast_config(record.attribute_in_database(:broadcast_config))
    current_config = normalized_broadcast_config(record.broadcast_config)
    return false if db_config == "no_broadcast" || current_config == "no_broadcast"

    any_non_takedown_change?(
      excluding: BROADCAST_TAKEDOWN_ATTRIBUTES,
      hierarchy_changed: hierarchy_changed,
      speakers_changed: speakers_changed,
    )
  end

  def sets_or_changes_page_id?
    return false if record.page_id.blank?
    return true if record.new_record?

    record.attribute_in_database(:page_id) != record.page_id
  end

  def any_non_takedown_change?(excluding:, hierarchy_changed:, speakers_changed: false)
    return true if hierarchy_changed || speakers_changed
    return true if image_removal_requested?
    return true if tag_list_modified?

    effective_changed_attributes.any? { |attr| excluding.exclude?(attr) }
  end

  def effective_changed_attributes
    record.changed.reject do |attr|
      next false unless attr == "data"

      old_data = (record.attribute_in_database(:data) || {}).compact_blank
      new_data = (record.data || {}).compact_blank
      old_data == new_data
    end
  end

  def image_removal_requested?
    (record.respond_to?(:remove_cover_image?) && record.remove_cover_image?) ||
      (record.respond_to?(:remove_banner_image?) && record.remove_banner_image?)
  end

  def tag_list_modified?
    return true if record.cached_tag_list_changed?
    return false unless record.instance_variable_defined?(:@tag_list)

    previous_tags = if record.persisted?
                      Array(record.attribute_in_database(:tags_array)).presence ||
                        record.attribute_in_database(:cached_tag_list).to_s.split(",").map(&:strip).compact_blank
                    else
                      []
                    end
    current_tags = record.tag_list.map(&:to_s)
    current_tags.sort != previous_tags.map(&:to_s).sort
  end

  def normalized_broadcast_config(value)
    return "no_broadcast" if value.nil?

    Event.broadcast_configs.key(value) || value.to_s
  end
end
