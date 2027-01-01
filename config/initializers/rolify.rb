require "rolify/adapters/active_record/role_adapter"

Rolify.configure do |config|
  # By default ORM adapter is ActiveRecord. uncomment to use mongoid
  # config.use_mongoid

  # Dynamic shortcuts for User class (user.admin? like methods). Default is: false
  # config.use_dynamic_shortcuts
end

Rolify.resource_types << "Space"
Rolify.resource_types << "Concept"

# Rolify 6.0.1 builds raw SQL strings in RoleAdapter#where, causing ActiveRecord 8's Arel
# compiler to set allow_retry: false and preventing automatic reconnect/retry on transient
# PgBouncer SSL drops. Prepend so this override survives Rolify::Adapter::Base.create's Kernel#load.
module RolifyRoleAdapterRetryable
  def where(relation, *args)
    return relation if args.empty?

    relation.where(build_arel_conditions(args))
  end

  private

  def build_arel_conditions(args)
    predicates = args.map do |arg|
      case arg
      when Hash then build_arel_query(arg[:name], arg[:resource])
      when String, Symbol then build_arel_query(arg.to_s)
      else raise ArgumentError, "Invalid argument type: only hash or string or a symbol allowed"
      end
    end
    predicates.reduce(:or)
  end

  def build_arel_query(role, resource = nil)
    return Arel::Nodes::False.new if role.nil?

    role_name = role.to_s
    return role_predicate(name: role_name) if resource == :any

    predicate = role_predicate(name: role_name, resource_type: nil, resource_id: nil)
    return predicate unless resource

    resource_type = resource.is_a?(Class) ? resource.to_s : resource.class.name
    predicate = predicate.or(role_predicate(name: role_name, resource_type: resource_type, resource_id: nil))
    return predicate if resource.is_a?(Class) || resource.id.nil?

    predicate.or(role_predicate(name: role_name, resource_type: resource_type, resource_id: resource.id))
  end

  def role_predicate(conditions)
    role_class.unscoped.where(conditions).where_clause.ast
  end
end

Rolify::Adapter::RoleAdapter.prepend(RolifyRoleAdapterRetryable)
