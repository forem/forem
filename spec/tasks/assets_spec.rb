require "rails_helper"
require "tmpdir"

RSpec.describe "Assets tasks", type: :task do
  describe "assets:clean_caches" do
    it "removes transient caches and gem archives while preserving git gems and bootsnap", :aggregate_failures do
      Dir.mktmpdir do |dir|
        root = Pathname.new(dir)
        assets = root.join("tmp/cache/assets")
        other_cache = root.join("tmp/cache/assets_test_cleanup")
        bootsnap = root.join("tmp/cache/bootsnap")
        archive = root.join("vendor/cache/example.gem")
        git_gem = root.join("vendor/cache/example-abc123")
        readme = root.join("vendor/cache/README")

        FileUtils.mkdir_p([assets, other_cache, bootsnap, git_gem])
        FileUtils.touch(assets.join("compiled.cache"))
        FileUtils.touch(other_cache.join("stale.tmp"))
        FileUtils.touch(bootsnap.join("compile-cache-iseq"))
        FileUtils.touch([archive, readme, git_gem.join("example.gemspec")])

        # The task globs relative paths. Keep it away from the suite's precompiled assets and vendored gems.
        task = Rake::Task["assets:clean_caches"]
        task.reenable
        Dir.chdir(dir) { task.invoke }

        expect(assets).not_to exist
        expect(other_cache).not_to exist
        expect(archive).not_to exist
        expect(readme).to be_file
        expect(git_gem).to be_directory
        expect(git_gem.join("example.gemspec")).to be_file
        expect(bootsnap).to be_directory
        expect(bootsnap.join("compile-cache-iseq")).to be_file
      end
    end
  end
end
