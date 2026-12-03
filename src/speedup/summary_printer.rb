require 'speedup/method_groups'
require 'speedup/report_page'

module SpeedUp

  # Shows how the time splits between the SketchUp API, Ruby and each
  # extension, and where the slowest API methods are called from.
  class SummaryPrinter

    include ReportPage

    MAX_METHODS = 10
    MAX_CALL_SITES = 3

    SKETCHUP_COLOR = '#F5C4B3'.freeze
    RUBY_COLOR = '#D3D1C7'.freeze
    MODULE_COLORS = %w[#534AB7 #7F77DD #AFA9EC #CECBF6 #1D9E75 #5DCAA5].freeze
    TEXT_COLOR = '#333333'.freeze
    LIGHT_TEXT_COLOR = '#FFFFFF'.freeze

    STYLE = <<-CSS.freeze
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
      }
      .legend { display: flex; flex-wrap: wrap; margin-top: 0.75rem; font-size: 13px; color: #555; }
      .legend span { display: flex; align-items: center; margin: 0 1.25rem 0.4rem 0; }
      .legend i { width: 10px; height: 10px; border-radius: 2px; margin-right: 6px; }
      .legend b { font-weight: 600; color: #333; margin: 0 4px; }
      td.sites div { white-space: nowrap; margin-bottom: 2px; font-size: 12px; }
    CSS

    # @param [RubyProf::Profile] result
    def self.supported?(result)
      thread = result.threads.first
      method = thread && thread.methods.first
      method.nil? || method.respond_to?(:call_trees)
    end

    # @param [RubyProf::Profile] result
    def initialize(result)
      @result = result
      @groups = MethodGroups.new
    end

    # @param [IO] output
    def print(output)
      methods = collect_methods
      total = methods.map { |method| method[:self_time] }.inject(0.0, :+)
      groups = groups(methods)
      body = <<-HTML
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
          #{rows(api_methods(methods), total)}
        </table>
      HTML
      output << page('SpeedUp summary', measure_mode(@result), body, style: STYLE)
    end

    private

    # Code outside the registered extensions, such as a profile test, is
    # grouped as one.
    #
    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String]
    def group_of(method_info)
      group = @groups.group_of(method_info)
      group.is_a?(String) && !@groups.extension?(group) ? :other : group
    end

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

    # @param [Array<Hash>] methods
    # @return [Array<Hash>] `:name`, `:self_time` and `:color` of each group.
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
        label = { global: 'Profiled block', other: 'Other code' }.fetch(name, name)
        groups << { name: label, self_time: times[name], color: color }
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

    # @param [Array<Hash>] groups
    # @param [Float] total
    # @return [String]
    def bar(groups, total)
      groups.reject { |group| group[:self_time] <= 0 }.map { |group|
        width = total > 0 ? 100 * group[:self_time] / total : 0
        title = "#{group[:name]}: #{duration(group[:self_time])}"
        label = width >= 12 ? "#{h(group[:name])} · #{duration(group[:self_time])}" : ''
        style = "width: #{format('%.3f', width)}%; background: #{group[:color]}; color: #{text_color(group[:color])}"
        %(<div style="#{style}" title="#{h(title)}">#{label}</div>)
      }.join("\n")
    end

    # Returns the text colour that contrasts most with a background colour.
    #
    # @param [String] background A colour such as `#534AB7`.
    # @return [String]
    def text_color(background)
      [TEXT_COLOR, LIGHT_TEXT_COLOR].max_by { |color| contrast(background, color) }
    end

    # Returns the contrast ratio of two colours, as WCAG defines it.
    #
    # @param [String] color1
    # @param [String] color2
    # @return [Float]
    def contrast(color1, color2)
      darker, lighter = [luminance(color1), luminance(color2)].minmax
      (lighter + 0.05) / (darker + 0.05)
    end

    # Returns a colour's relative luminance, as WCAG defines it.
    #
    # @param [String] color A colour such as `#534AB7`.
    # @return [Float]
    def luminance(color)
      red, green, blue = color.delete('#').scan(/../).map { |hex|
        value = hex.to_i(16) / 255.0
        value <= 0.03928 ? value / 12.92 : ((value + 0.055) / 1.055)**2.4
      }
      (0.2126 * red) + (0.7152 * green) + (0.0722 * blue)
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
        detail = %(<i class="muted">#{site[:called]} × · #{duration(site[:self_time])}</i>)
        "#{source_link(file, line)} #{detail}"
      }
      more = sites.size - MAX_CALL_SITES
      lines << %(<span class="muted">#{more} more</span>) if more > 0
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
          <td class="method">#{h(method_name(method[:name]))}</td>
          <td class="number">#{duration(method[:self_time])}</td>
          <td class="number">#{h(percent(method[:self_time], total))}</td>
          <td class="number">#{method[:called]}</td>
          <td class="number">#{duration(per_call)}</td>
          <td class="sites">#{call_sites(method)}</td>
        </tr>
        HTML
      }.join
    end

  end # class

end # module
