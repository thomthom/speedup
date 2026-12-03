require 'speedup/callstack_printer'
require 'speedup/profile_test'
require 'speedup/results_window'
require 'speedup/summary_printer'


module SpeedUp

  def self.profile(&block)
    unless defined?(RubyProf)
      UI.messagebox('ruby-prof is not loaded. Run SpeedUp > Setup to install it.')
      return
    end

    Sketchup.status_text = 'Profiling...'
    # trace_file = File.join(Sketchup.temp_dir, 'profup-graph.html')
    # ENV['RUBY_PROF_TRACE'] = trace_file
    # RubyProf.exclude_threads = Thread.list.select{ |t| t != Thread.current }
    options = {
      # include_threads: [Thread.current],
      # merge_fibers: true
    }
    # https://github.com/ruby-prof/ruby-prof/commit/dbb0e6f0735d86dc47a8e38b44dfe6f672997c7f
    # https://github.com/ruby-prof/ruby-prof/issues/271
    # https://ruby-prof.github.io/#merge-threads
    options[:merge_fibers] = true if RubyProf::VERSION.to_f <= 1.4
    # ruby-prof took positional arguments before 0.16.
    profiler = if Gem::Version.new(RubyProf::VERSION) < Gem::Version.new('0.16')
                 RubyProf::Profile.new
               else
                 RubyProf::Profile.new(options)
               end
    # Eliminate SpeedUp.profile and the profile test runner appearing at the
    # top of the call stack. ruby-prof 0.16 and older can't exclude methods.
    if profiler.respond_to?(:exclude_singleton_methods!)
      profiler.exclude_singleton_methods!(SpeedUp, :profile)
      profiler.exclude_singleton_methods!(ProfileTest, :run)
    end
    started = Time.now
    begin
      profiler.start
      yield
    ensure
      result = profiler.stop
      elapsed = Time.now - started
    end

    reports = []
    # The summary needs the call tree that ruby-prof records from 1.0.
    if SummaryPrinter.supported?(result)
      Sketchup.status_text = 'Generating summary...'
      reports << self.write_report('summary', 'Summary', 'profup-summary.html') { |file|
        SummaryPrinter.new(result).print(file)
      }
    end
    # ruby-prof has a flame graph from 2.0. Only HtmlDialog shows it, which
    # every SketchUp with ruby-prof 2.0 has.
    if defined?(RubyProf::FlameGraphPrinter)
      Sketchup.status_text = 'Generating flame graph...'
      reports << self.write_report('flame_graph', 'Flame graph', 'profup-flame-graph.html') { |file|
        RubyProf::FlameGraphPrinter.new(result).print(file)
      }
    end
    Sketchup.status_text = 'Generating call stack report...'
    reports << self.write_report('call_stack', 'Call stack', 'profup-callstack.html') { |file|
      CallStackPrinter.new(result).print(file)
    }
    Sketchup.status_text = 'Generating graph report...'
    reports << self.write_report('graph', 'Graph', 'profup-graph.html') { |file|
      RubyProf::GraphHtmlPrinter.new(result).print(file)
    }

    Sketchup.status_text = 'Profiling done!'
    self.show_results(reports, elapsed)
  end

  # Writes a report to SketchUp's temporary folder.
  #
  # @param [String] report_id
  # @param [String] label
  # @param [String] file_name
  # @yieldparam [File] file
  # @return [Hash] The report's `:id`, `:label` and `:path`.
  def self.write_report(report_id, label, file_name, &block)
    path = File.join(Sketchup.temp_dir, file_name)
    File.open(path, 'w', &block)
    { id: report_id, label: label, path: path }
  end

end # module
