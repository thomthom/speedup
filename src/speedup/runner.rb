require 'speedup/callstack_printer'
require 'speedup/profile_test'
require 'speedup/results_window'


module SpeedUp

  def self.profile(&block)
    unless defined?(RubyProf)
      UI.messagebox('ruby-prof is not loaded. Run SpeedUp > Setup to install it.')
      return
    end

    Sketchup.status_text = "Profiling..."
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
    profiler = RubyProf::Profile.new(options)
    # Eliminate SpeedUp.profile appearing at the top of the call stack.
    profiler.exclude_singleton_methods!(SpeedUp, :profile)
    begin
      profiler.start
      yield
    ensure
      result = profiler.stop
    end

    Sketchup.status_text = "Generating graph report..."
    graph_report = File.join(Sketchup.temp_dir, 'profup-graph.html')
    File.open(graph_report, 'w') { |file|
      printer = RubyProf::GraphHtmlPrinter.new(result)
      printer.print(file)
    }

    Sketchup.status_text = "Generating callstack report..."
    callstack_report = File.join(Sketchup.temp_dir, 'profup-callstack.html')
    File.open(callstack_report, 'w') { |file|
      printer = CallStackPrinter.new(result)
      printer.print(file)
    }

    Sketchup.status_text = "Profiling done!"
    self.show_results(graph_report, callstack_report)
  end

end # module
