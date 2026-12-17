# Knapsack Pro Queue Mode invokes RSpec's `before(:suite)` once per queue batch
# inside the same Ruby process. Flipper::TestHelp#flipper_configure allocates a
# new in-memory adapter on every `before(:suite)` call and only clears
# `Thread.current[:flipper_instance]` on the RSpec thread, leaving long-lived
# Capybara/Puma server threads pinned to the previous batch's orphaned Memory
# adapter so flags enabled in subsequent system specs appear disabled.
#
# Clear thread-local Flipper instances across all live threads whenever
# `flipper_configure` rebinds the shared test adapter.
module FlipperTestHelpThreadReset
  def flipper_configure
    super
    Thread.list.each do |thread|
      thread[:flipper_instance] = nil
      thread[:__flipper_named_instances__] = nil
    end
  end
end

if defined?(Flipper::TestHelp) && !(Flipper::TestHelp <= FlipperTestHelpThreadReset)
  Flipper::TestHelp.prepend(FlipperTestHelpThreadReset)
end
