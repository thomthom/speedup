require 'fileutils'

require 'speedup/callstack_printer'
require 'speedup/profile_run'
require 'speedup/profile_test'
require 'speedup/results_window'
require 'speedup/summary'
require 'speedup/summary_printer'


module SpeedUp

  # Leaves the methods of a module or class out of every later profile. Use it
  # for code that runs alongside the profiled code but isn't part of it, such as
  # a tool's own observers. Their time counts towards the methods that call
  # them. Profiles made with ruby-prof 0.16 and older still include them, as it
  # can't exclude methods.
  #
  # @example
  #   SpeedUp.exclude(MyTool::ModelChangeObserver)
  #
  # @param [Module] mod Its own instance methods and singleton methods are
  #   excluded, including methods defined after this call.
  # @return [nil]
  def self.exclude(mod)
    self.excluded_modules << mod unless self.excluded_modules.include?(mod)
    nil
  end

  # @return [Array<Module>]
  def self.excluded_modules
    @excluded_modules ||= []
  end

  # @param [Boolean] show_results Whether to write the reports and show them in
  #   the Profiling Results window.
  # @return [ProfileRun, nil] `nil` when ruby-prof isn't loaded.
  def self.profile(show_results: true, &block)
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
    # top of the call stack, and leave out the modules given to SpeedUp.exclude.
    # ruby-prof 0.16 and older can't exclude methods.
    if profiler.respond_to?(:exclude_singleton_methods!)
      profiler.exclude_singleton_methods!(SpeedUp, :profile)
      profiler.exclude_singleton_methods!(ProfileTest, :run)
      self.excluded_modules.each { |mod| self.exclude_module(profiler, mod) }
    end
    started = Time.now
    begin
      profiler.start
      yield
    ensure
      result = profiler.stop
      elapsed = Time.now - started
    end

    summary = nil
    if Summary.supported?(result)
      Sketchup.status_text = 'Summarizing...'
      summary = Summary.new(result)
    end
    self.show_profile_reports(result, summary, elapsed) if show_results
    Sketchup.status_text = 'Profiling done!'
    ProfileRun.new(elapsed, summary)
  end

  # @param [RubyProf::Profile] profiler
  # @param [Module] mod
  def self.exclude_module(profiler, mod)
    methods = mod.instance_methods(false) + mod.private_instance_methods(false)
    profiler.exclude_methods!(mod, *methods)
    singleton = mod.singleton_class
    methods = singleton.instance_methods(false) + singleton.private_instance_methods(false)
    profiler.exclude_singleton_methods!(mod, *methods)
  end

  # Writes the reports of a profile run to a folder of their own, and shows
  # them in the Profiling Results window.
  #
  # @param [RubyProf::Profile] result
  # @param [Summary, nil] summary
  # @param [Float] elapsed
  def self.show_profile_reports(result, summary, elapsed)
    folder = self.create_report_folder
    reports = []
    if summary
      Sketchup.status_text = 'Generating summary...'
      reports << self.write_report(folder, 'summary', 'Summary', 'profup-summary.html') { |file|
        SummaryPrinter.new(summary).print(file)
      }
    end
    # ruby-prof has a flame graph from 2.0. Only HtmlDialog shows it, which
    # every SketchUp with ruby-prof 2.0 has.
    if defined?(RubyProf::FlameGraphPrinter)
      Sketchup.status_text = 'Generating flame graph...'
      reports << self.write_report(folder, 'flame_graph', 'Flame graph', 'profup-flame-graph.html') { |file|
        RubyProf::FlameGraphPrinter.new(result).print(file)
      }
    end
    Sketchup.status_text = 'Generating call stack report...'
    reports << self.write_report(folder, 'call_stack', 'Call stack', 'profup-callstack.html') { |file|
      CallStackPrinter.new(result).print(file)
    }
    Sketchup.status_text = 'Generating graph report...'
    reports << self.write_report(folder, 'graph', 'Graph', 'profup-graph.html') { |file|
      RubyProf::GraphHtmlPrinter.new(result).print(file)
    }
    self.show_results(reports, elapsed, folder)
  end

  # Writes a report to the folder of a profile run.
  #
  # @param [String] folder
  # @param [String] report_id
  # @param [String] label
  # @param [String] file_name
  # @yieldparam [File] file
  # @return [Hash] The report's `:id`, `:label` and `:path`.
  def self.write_report(folder, report_id, label, file_name, &block)
    path = File.join(folder, file_name)
    File.open(path, 'w', &block)
    { id: report_id, label: label, path: path }
  end

  # Creates a folder for the reports of one profile run, so that a results
  # window keeps showing its own run's reports after the next run. Its name
  # starts with the process id, because every running SketchUp shares the
  # temporary folder.
  #
  # @return [String]
  def self.create_report_folder
    self.remove_abandoned_report_folders
    name = "#{Process.pid}-#{(Time.now.to_f * 1000).round}"
    folder = File.join(self.reports_root, name)
    FileUtils.mkdir_p(folder)
    folder
  end

  # @return [String] The folder that holds the folders of the profile runs.
  def self.reports_root
    File.join(Sketchup.temp_dir, 'SpeedUp')
  end

  # Removes the report folders of SketchUp processes that have ended. A
  # results window removes its folder when it closes, but a window that is
  # open when SketchUp quits or crashes leaves its folder behind.
  def self.remove_abandoned_report_folders
    root = self.reports_root
    return unless File.directory?(root)

    Dir.entries(root).each { |name|
      pid = name[/\A\d+(?=-)/]
      next if pid.nil? || self.process_running?(pid.to_i)

      FileUtils.rm_rf(File.join(root, name))
    }
  end

  # @param [Integer] pid
  def self.process_running?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    # The process exists, but belongs to another user.
    true
  end

end # module
