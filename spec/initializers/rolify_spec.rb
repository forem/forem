# rubocop:disable RSpec/FilePath, RSpec/SpecFilePathFormat
require "rails_helper"

RSpec.describe Rolify::Adapter::RoleAdapter, type: :initializer do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:tag) { create(:tag) }

  def allow_retry_for(relation)
    ActiveRecord::Base.connection.__send__(:to_sql_and_binds, relation.arel).last
  end

  it "compiles role queries with allow_retry enabled across prepared and unprepared modes", :aggregate_failures do
    role_queries = [
      [{ name: :spam, resource: nil }], [{ name: :tag_moderator, resource: :any }],
      [{ name: :single_resource_admin, resource: Article }], [{ name: :tag_moderator, resource: tag }],
      [{ name: :tag_moderator, resource: Tag.new }], [{ name: nil, resource: nil }], %i[spam suspended]
    ].map { |args| User.adapter.where(user.roles, *args) }
    [*role_queries, User.with_role(:admin), User.without_role(:suspended)].each do |relation|
      expect(allow_retry_for(relation)).to be(true)
      ActiveRecord::Base.connection.unprepared_statement { expect(allow_retry_for(relation)).to be(true) }
    end
  end

  it "reconnects and retries when PgBouncer drops the SSL connection during a role lookup" do
    isolated_pool = ActiveRecord::ConnectionAdapters::ConnectionPool.new(ActiveRecord::Base.connection_pool.pool_config)
    failed_once = false
    isolated_pool.with_connection do |conn|
      conn.execute("SELECT 1")
      raw_conn = conn.instance_variable_get(:@raw_connection)
      orig_async_exec = raw_conn.method(:async_exec)
      raw_conn.define_singleton_method(:async_exec) do |*args, **kwargs, &block|
        if !failed_once && args.first.to_s.include?('"roles"')
          failed_once = true
          close
          raise PG::ConnectionBad, "PQconsumeInput() FATAL:  invalid server parameter\nSSL connection closed\n"
        end
        orig_async_exec.call(*args, **kwargs, &block)
      end
      relation = User.adapter.where(user.roles, name: :spam, resource: nil)
      expect(conn.unprepared_statement { conn.select_all(relation.arel, "Role Load") }.to_a).to eq([])
      expect(failed_once).to be(true)
    end
  ensure
    isolated_pool&.disconnect!
  end

  it "preserves Rolify matching semantics, edge cases, and reload resilience", :aggregate_failures do
    [[:spam], [:single_resource_admin, Article], [:tag_moderator, tag]].each { |args| user.add_role(*args) }
    expect(user).to be_spam.and(be_spam_or_suspended).and(be_tag_moderator)
    expect(user.suspended?).to be(false)
    expect(user.single_resource_admin_for?(Article)).to be(true)
    expect(user.single_resource_admin_for?(Comment)).to be(false)
    expect(user.tag_moderator?(tag: tag)).to be(true)
    expect(user.tag_moderator?(tag: create(:tag))).to be(false)
    expect(user.tag_moderator?(tag: Tag.new)).to be(false)
    expect(User.with_role(:spam)).to include(user)
    expect(User.without_role(:spam)).not_to include(user)
    expect(User.adapter.where(user.roles, name: nil).to_a).to eq([])
    expect(User.adapter.where(user.roles)).to eq(user.roles)
    expect { User.adapter.where(user.roles, 123) }.to raise_error(ArgumentError)
    user.association(:roles).reset
    roles_relation = user.roles.all
    Role.where(name: "unrelated").scoping do
      expect(user.spam?).to be(true)
      expect(User.with_role(:spam)).to include(user)
      expect(User.adapter.where(roles_relation, name: :spam).pluck(:name)).to eq(["spam"])
    end
    load "rolify/adapters/active_record/role_adapter.rb"
    expect(allow_retry_for(User.adapter.where(user.roles, name: :spam))).to be(true)
  end
end
# rubocop:enable RSpec/FilePath, RSpec/SpecFilePathFormat
