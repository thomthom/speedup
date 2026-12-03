require 'cgi'
require 'rbconfig'

module SpeedUp

  # Writes an HTML report that shows how much time the SketchUp API, Ruby and
  # each top-level module took, and which lines called the slowest SketchUp
  # API methods.
  #
  # It needs ruby-prof 1.0 or newer, which records where each call was made.
  class SummaryPrinter

    # Top-level modules of the SketchUp API.
    API_NAMESPACES = %w[
      Geom Layout LanguageHandler Length Sketchup SketchupExtension UI
    ].freeze

    # How many SketchUp API methods the report lists.
    MAX_METHODS = 10

    # How many call sites the report lists for each method.
    MAX_CALL_SITES = 3

    # Colours of the groups in the bar: SketchUp, Ruby, then the modules in
    # order of time.
    SKETCHUP_COLOR = '#F5C4B3'.freeze
    RUBY_COLOR = '#D3D1C7'.freeze
    MODULE_COLORS = %w[#534AB7 #7F77DD #AFA9EC #CECBF6 #1D9E75 #5DCAA5].freeze

    # @param [RubyProf::Profile] result
    def self.supported?(result)
      thread = result.threads.first
      method = thread && thread.methods.first
      method.nil? || method.respond_to?(:call_trees)
    end

    # @param [RubyProf::Profile] result
    def initialize(result)
      @result = result
      @ruby_dirs = [RbConfig::CONFIG['rubylibdir'], *Gem.path].compact.map { |dir| normalize(dir) }
      # This finds SketchUp's own Ruby files, not SpeedUp's.
      @sketchup_dir = normalize(Sketchup.find_support_file('Tools')) # rubocop:disable SketchupSuggestions/SketchupFindSupportFile
    end

    # @param [IO] output
    def print(output)
      methods = collect_methods
      total = methods.map { |method| method[:self_time] }.inject(0.0, :+)
      output << page(groups(methods), api_methods(methods), total)
    end

    private

    # Combines each method's figures from all threads.
    #
    # @return [Array<Hash>]
    def collect_methods
      methods = {}
      @result.threads.each { |thread|
        thread.methods.each { |method_info|
          method = methods[method_info.full_name] ||= {
            name: method_info.full_name,
            group: group_of(method_info),
            self_time: 0.0,
            called: 0,
            call_sites: Hash.new { |hash, key| hash[key] = { called: 0, self_time: 0.0 } },
          }
          method[:self_time] += method_info.self_time
          method[:called] += method_info.called
          method_info.call_trees.call_trees.each { |call_tree|
            site = method[:call_sites][[call_tree.source_file, call_tree.line]]
            site[:called] += call_tree.called
            site[:self_time] += call_tree.self_time
          }
        }
      }
      methods.values
    end

    # Returns `:sketchup`, `:ruby` or the name of the method's top-level
    # module.
    #
    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String]
    def group_of(method_info)
      # ruby-prof's root entry holds the time of the block passed to
      # SpeedUp.profile itself.
      return 'Profiled block' if method_info.klass_name == '[global]'

      root = root_namespace(method_info.klass_name)
      source_file = method_info.source_file.to_s
      if source_file.empty? || source_file.start_with?('<internal:')
        return API_NAMESPACES.include?(root) ? :sketchup : :ruby
      end

      path = normalize(source_file)
      return :ruby if @ruby_dirs.any? { |dir| path.start_with?(dir) }
      return :sketchup if @sketchup_dir && path.start_with?(@sketchup_dir)

      root
    end

    # Returns the top-level module of a class name as ruby-prof writes it, such
    # as `Sketchup` for `<Class::Sketchup::Face>`.
    #
    # @param [String] klass_name
    # @return [String]
    def root_namespace(klass_name)
      klass_name.sub(/\A<\w+::(.+)>\z/, '\1').split('::').first.to_s
    end

    # @param [String, nil] path
    # @return [String, nil]
    def normalize(path)
      return nil if path.nil?

      path = File.expand_path(path)
      path = path.downcase if Sketchup.platform == :platform_win
      path.end_with?('/') ? path : "#{path}/"
    end

    # @param [Array<Hash>] methods
    # @return [Array<Hash>] Each group's `:name`, `:self_time` and `:color`,
    #   SketchUp and Ruby first, then the modules from slowest to fastest.
    def groups(methods)
      times = Hash.new(0.0)
      methods.each { |method| times[method[:group]] += method[:self_time] }
      modules = (times.keys - [:sketchup, :ruby]).sort_by { |name| -times[name] }
      groups = [
        { name: 'SketchUp API', self_time: times[:sketchup], color: SKETCHUP_COLOR },
        { name: 'Ruby', self_time: times[:ruby], color: RUBY_COLOR },
      ]
      modules.each_with_index { |name, index|
        color = MODULE_COLORS[index % MODULE_COLORS.size]
        groups << { name: name, self_time: times[name], color: color }
      }
      groups
    end

    # @param [Array<Hash>] methods
    # @return [Array<Hash>]
    def api_methods(methods)
      methods.select { |method| method[:group] == :sketchup }
             .sort_by { |method| -method[:self_time] }
             .first(MAX_METHODS)
    end

    # @param [Float] seconds
    # @return [String]
    def duration(seconds)
      if seconds >= 1
        format('%.2f s', seconds)
      elsif seconds >= 0.001
        format('%.1f ms', seconds * 1000)
      else
        format('%.1f µs', seconds * 1_000_000)
      end
    end

    # @param [Float] part
    # @param [Float] total
    # @return [String]
    def percent(part, total)
      return '0' if total <= 0

      value = 100 * part / total
      value >= 1 || value.zero? ? value.round.to_s : '<1'
    end

    def h(text)
      CGI.escapeHTML(text.to_s)
    end

    # @param [Array<Hash>] groups
    # @param [Float] total
    # @return [String]
    def bar(groups, total)
      groups.reject { |group| group[:self_time] <= 0 }.map { |group|
        width = total > 0 ? 100 * group[:self_time] / total : 0
        title = "#{group[:name]}: #{duration(group[:self_time])}"
        label = width >= 12 ? "#{h(group[:name])} · #{duration(group[:self_time])}" : ''
        %(<div style="width: #{format('%.3f', width)}%; background: #{group[:color]}" ) +
          %(title="#{h(title)}">#{label}</div>)
      }.join("\n")
    end

    # @param [Array<Hash>] groups
    # @param [Float] total
    # @return [String]
    def legend(groups, total)
      groups.map { |group|
        %(<span><i style="background: #{group[:color]}"></i>#{h(group[:name])} ) +
          %(<b>#{duration(group[:self_time])}</b> · #{h(percent(group[:self_time], total))}%</span>)
      }.join("\n")
    end

    # @param [Hash] method
    # @return [String]
    def call_sites(method)
      sites = method[:call_sites].sort_by { |_location, site| -site[:self_time] }
      lines = sites.first(MAX_CALL_SITES).map { |(file, line), site|
        file ||= '(unknown)'
        location = "#{File.basename(file)}:#{line}"
        detail = %(<i>#{site[:called]} × · #{duration(site[:self_time])}</i>)
        if File.file?(file)
          %(<a href="file://#{h(file)}##{line}" title="#{h(file)}:#{line}">#{h(location)}</a> #{detail})
        else
          %(<span class="no-file">#{h(file)}:#{line}</span> #{detail})
        end
      }
      more = sites.size - MAX_CALL_SITES
      lines << %(<span class="more">#{more} more</span>) if more > 0
      lines.map { |line| %(<div>#{line}</div>) }.join
    end

    # @param [Array<Hash>] methods
    # @param [Float] total
    # @return [String]
    def rows(methods, total)
      return '<tr><td colspan="6" class="empty">No SketchUp API calls.</td></tr>' if methods.empty?

      methods.map { |method|
        per_call = method[:called] > 0 ? method[:self_time] / method[:called] : 0
        <<-HTML
        <tr>
          <td class="method">#{h(method[:name])}</td>
          <td class="number">#{duration(method[:self_time])}</td>
          <td class="number">#{h(percent(method[:self_time], total))}</td>
          <td class="number">#{method[:called]}</td>
          <td class="number">#{duration(per_call)}</td>
          <td class="sites">#{call_sites(method)}</td>
        </tr>
        HTML
      }.join
    end

    # @return [String]
    def measure_mode
      if @result.respond_to?(:measure_mode_name)
        @result.measure_mode_name
      else
        'Wall Time'
      end
    end

    # @param [Array<Hash>] groups
    # @param [Array<Hash>] api_methods
    # @param [Float] total
    # @return [String]
    def page(groups, api_methods, total)
      <<-HTML
      <!DOCTYPE html>
      <html>
      <head>
      <meta charset="utf-8">
      <title>SpeedUp summary</title>
      <style>
        body {
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", sans-serif;
          background: #F5F7FB;
          color: #333;
          margin: 0;
          font-size: 14px;
        }
        header { background: #0D2483; color: #fff; padding: 1.5rem 2rem; }
        header h6 {
          margin: 0 0 0.5rem;
          font-size: 0.75rem;
          text-transform: uppercase;
          letter-spacing: 1.5px;
          color: rgba(255, 255, 255, 0.6);
        }
        header h1 { margin: 0; font-size: 2rem; }
        main { padding: 1.5rem 2rem 3rem; }
        h2 { font-size: 1.1rem; margin: 1.5rem 0 0.75rem; }
        h2:first-child { margin-top: 0; }
        .bar {
          display: flex;
          height: 30px;
          border-radius: 4px;
          overflow: hidden;
          background: #fff;
        }
        .bar div {
          min-width: 2px;
          margin-right: 2px;
          line-height: 30px;
          padding: 0 8px;
          box-sizing: border-box;
          font-size: 12px;
          white-space: nowrap;
          overflow: hidden;
          color: #333;
        }
        .legend { display: flex; flex-wrap: wrap; margin-top: 0.75rem; font-size: 13px; color: #555; }
        .legend span { display: flex; align-items: center; margin: 0 1.25rem 0.4rem 0; }
        .legend i { width: 10px; height: 10px; border-radius: 2px; margin-right: 6px; }
        .legend b { font-weight: 600; color: #333; margin-right: 4px; }
        table { width: 100%; border-collapse: collapse; background: #fff; font-size: 13px; }
        th {
          text-align: left;
          background: #F3F9FE;
          padding: 0.75rem;
          font-size: 12px;
          text-transform: uppercase;
          letter-spacing: 1px;
          font-weight: 600;
        }
        th.number { text-align: right; }
        td { padding: 0.6rem 0.75rem; border-top: 1px solid #EEF1F6; vertical-align: top; }
        td.method { font-family: Consolas, Menlo, monospace; font-size: 12.5px; }
        td.number { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
        td.sites { font-family: Consolas, Menlo, monospace; font-size: 12px; }
        td.sites div { white-space: nowrap; margin-bottom: 2px; }
        td.sites a { color: #0D2483; }
        td.sites i, .more { font-style: normal; color: #888; }
        .no-file { color: #888; }
        td.empty { color: #888; text-align: center; padding: 1.5rem; }
      </style>
      </head>
      <body>
      <header>
        <h6>SpeedUp summary</h6>
        <h1>#{h(measure_mode)}</h1>
      </header>
      <main>
        <h2>Where the time goes</h2>
        <div class="bar">
        #{bar(groups, total)}
        </div>
        <div class="legend">
        #{legend(groups, total)}
        </div>
        <h2>Slowest SketchUp API methods</h2>
        <table>
          <tr>
            <th>Method</th>
            <th class="number">Self time</th>
            <th class="number">%</th>
            <th class="number">Calls</th>
            <th class="number">Per call</th>
            <th>Called from</th>
          </tr>
          #{rows(api_methods, total)}
        </table>
      </main>
      </body>
      </html>
      HTML
    end

  end # class

end # module
