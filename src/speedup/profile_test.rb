require 'benchmark'


module SpeedUp

  class ProfileTest

    def self.test_name
      self.name.split('::').last.match(/(?:PR_)?(.+)/)[1]
    end

    # TODO: Move to separate file.
    # https://stackoverflow.com/a/4079031/486990
    module NaturalSort
      def self.sort(enumerable)
        enumerable.sort_by { |item| self.naturalized(item) }
      end

      def self.naturalized(item)
        string = item.to_s
        string.scan(/[^\d.]+|[\d.]+/).collect { |f| f.match(/\d+(\.\d+)?/) ? f.to_f : f }
      end
    end # module

    def self.tests
      profile_tests = public_instance_methods(true).grep(/^profile_/i).sort
      NaturalSort.sort(profile_tests)
    end

    # Marks the test defined next as one of several to compare in a benchmark,
    # as a variant in a group. Tools that chart benchmarks, such as the
    # SketchUp bridge, then draw the tests of a group side by side, with a
    # color for each variant.
    # @example
    #   compare group: '250 mm', variant: 'connected'
    #   def profile_radius_250_connected
    #     # ...
    #   end
    # @param [String, Numeric] group
    # @param [String] variant
    # @return [nil]
    # @raise [ArgumentError] when the group or the variant is missing, when
    #   the method defined next isn't a test, or when another test of the
    #   class has the same group and variant.
    def self.compare(group: nil, variant: nil)
      # Ruby 2.0 has no required keyword arguments.
      raise ArgumentError, 'compare needs a group and a variant' if group.nil? || variant.nil?

      pending_comparison!
      @next_comparison = { group: group, variant: variant }
      nil
    end

    # @param [Symbol] profile_method
    # @return [Hash, nil] The test's `:group` and `:variant`, or `nil` when
    #   it isn't marked with {.compare}.
    def self.comparison(profile_method)
      comparison = comparisons[profile_method.to_sym]
      return comparison if comparison
      return nil unless superclass.respond_to?(:comparison)

      superclass.comparison(profile_method)
    end

    def self.comparisons
      @comparisons ||= {}
    end
    private_class_method :comparisons

    # A {.compare} applies to the method defined right after it, which must
    # be a test.
    def self.method_added(method)
      super
      comparison = @next_comparison
      return if comparison.nil?

      @next_comparison = nil
      unless method.to_s.start_with?('profile_')
        raise ArgumentError, "compare must be followed by a test, not by #{method}"
      end

      taken = comparisons.key(comparison)
      raise ArgumentError, "#{method} has the same group and variant as #{taken}" if taken && taken != method

      comparisons[method] = comparison
    end

    # Raises if a {.compare} is still waiting for its test.
    def self.pending_comparison!
      return if @next_comparison.nil?

      @next_comparison = nil
      raise ArgumentError, 'compare must be followed by a test'
    end
    private_class_method :pending_comparison!

    # Defined after the method it calls, as Ruby calls it for itself too.
    def self.singleton_method_added(method)
      super
      pending_comparison!
    end

    def self.each_test_with_name(&block)
      self.tests.each { |method|
        name = method.to_s.match(/profile_(.+)/)[1]
        name.tr!('_', ' ')
        yield(method, name)
      }
    end

    def self.reload
      original_verbose = $VERBOSE
      random_profile_method = self.instance_methods.grep(/^profile_/).first
      path = self.instance_method(random_profile_method).source_location.first
      # Loading the file marks its tests again, so that a removed {.compare}
      # no longer applies. Tests defined in other files keep their marks.
      comparisons.delete_if { |test, _| instance_method(test).source_location.first == path }
      @next_comparison = nil
      $VERBOSE = nil
      load path
    ensure
      $VERBOSE = original_verbose
    end

    # TODO: https://stackoverflow.com/questions/5881474/before-after-suite-when-using-ruby-minitest

    # TODO: Reload profile test files.

    # @param [Symbol] profile_method
    # @param [Boolean] show_results Whether to write the reports and show them
    #   in the Profiling Results window.
    # @return [ProfileRun, nil] `nil` when ruby-prof isn't loaded.
    def self.run(profile_method, show_results: true)
      self.reload
      GC.start # Try to make garbage collection a bit more predictable
      instance = self.new
      instance.send(:setup_testcase)
      instance.send(:setup)
      run = SpeedUp.profile(show_results: show_results) do
        instance.send(profile_method)
      end
      instance.send(:teardown)
      instance.send(:teardown_testcase)
      run
    end

    # Runs every test with `Benchmark`, which prints the times to the Ruby
    # Console.
    #
    # @return [Hash{Symbol => Float}] How long each test took, in seconds.
    def self.benchmark
      self.reload
      instance = self.new
      label_size = tests.map { |t| t.to_s.size }.max
      instance.send(:setup_testcase)
      times = {}
      Benchmark.bm(label_size) do |x|
        self.each_test_with_name { |method, name|
          GC.start # Try to make garbage collection a bit more predictable
          instance.send(:setup)
          times[method] = x.report(name) { instance.send(method) }.real
          instance.send(:teardown)
        }
      end
      instance.send(:teardown_testcase)
      times
    end

    def setup; end
    def teardown; end

    def setup_testcase; end
    def teardown_testcase; end

  end # class

end # module
