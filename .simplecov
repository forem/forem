SimpleCov.configure do
  coverage_dir("coverage/simplecov")

  skip "/spec/"
  skip "/app/controllers/admin/"
  skip "/app/lib/black_box/"
  skip "/app/views/admin/"

  enable_coverage :branch

  group "Decorators", "app/decorators"
  group "Errors", "app/errors"
  group "Liquid tags", "app/liquid_tags"
  group "Policies", "app/policies"
  group "Queries", "app/queries"
  group "Sanitizers", "app/sanitizers"
  group "Serializers", "app/serializers"
  group "Services", "app/services"
  group "Uploaders", "app/uploaders"
  group "View objects", "app/view_objects"
end
