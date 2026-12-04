module SpeedUp

  # What a profile run measured, as `SpeedUp.profile` returns it.
  class ProfileRun

    # @return [Float] How long the profiled code ran under the profiler, in
    #   seconds, including starting and stopping the profiler. The summary's
    #   percentages are of its own total instead.
    attr_reader :time

    # @return [Summary, nil] `nil` with ruby-prof older than 1.0, which doesn't
    #   record the call tree that the summary needs.
    attr_reader :summary

    # @param [Float] time
    # @param [Summary, nil] summary
    def initialize(time, summary)
      @time = time
      @summary = summary
    end

    # @return [Hash]
    def to_h
      { time: @time, summary: @summary ? @summary.to_h : nil }
    end

    # Keeps the Ruby Console from listing every figure after a run.
    #
    # @return [String]
    def inspect
      hot_spot = @summary && @summary.hot_path.find { |row| row[:hot] }
      hot_spot_text = hot_spot ? ", hot spot: #{hot_spot[:method] || 'the profiled block'}" : ''
      "#<#{self.class.name} #{format('%.3f', @time)} s#{hot_spot_text}>"
    end

  end # class

end # module
