require 'speedup/method_groups'
require 'speedup/report_page'

module SpeedUp

  # Shows which extensions the time went to, the hot path through the call
  # tree, and the SketchUp API calls that took the most time.
  #
  # Ruby code runs several times slower under the profiler than SketchUp API
  # calls, whose times are close to what they are without it.
  class SummaryPrinter

    include ReportPage

    MAX_HOT_CALLS = 6
    MAX_API_CALLS = 10
    # The rest of the API calls are shown when the user asks for them.
    SHOWN_API_CALLS = 5

    NUMBER_HEADINGS = ['Time', '%', 'Total %', 'Self %', 'Calls', 'Per call'].freeze

    HEADING_TITLES = {
      'Time' => 'Measured under the profiler, which slows Ruby code more than SketchUp API calls.',
      'Self %' => 'Time in the method itself, including the blocks it gave to Ruby and SketchUp API methods.',
      'Line' => 'Repeated calls from one method to another are counted on the line of the first call.',
    }.freeze

    FLAME = '<svg class="flame" viewBox="0 0 16 16" width="13" height="13">' \
            '<title>No call from here takes more than half of the time, so the hot path ends here.</title>' \
            '<path fill="#D85A30" d="M8 1c.5 2.5 3.5 4 3.5 8a3.5 3.5 0 0 1-7 0c0-1.6.8-2.6 ' \
            '1.6-3.4.2 1.3.8 2 1.6 2.2C7 5.8 7.2 3.4 8 1z"/></svg>'.freeze

    BLOCK_TAG = '<span class="tag" title="The time of the block it ran is counted here.">ran a block</span>'.freeze

    OTHER_COLOR = '#D3D1C7'.freeze
    EXTENSION_COLORS = %w[#534AB7 #7F77DD #AFA9EC #CECBF6 #1D9E75 #5DCAA5].freeze
    # From cool to hot, for a share of 0%, 10%, 30% and 60% or more.
    HEAT_COLORS = [[0, '#FAC775'], [10, '#EF9F27'], [30, '#D85A30'], [60, '#A32D2D']].freeze
    TEXT_COLOR = '#333333'.freeze
    LIGHT_TEXT_COLOR = '#FFFFFF'.freeze

    STYLE = <<-CSS.freeze
      .extensions {
        display: flex;
        height: 30px;
        border-radius: 4px;
        overflow: hidden;
        background: #fff;
      }
      .extensions div {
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
      td.bar { width: 140px; }
      td.bar div { height: 8px; margin-top: 5px; background: #EEF1F6; border-radius: 2px; overflow: hidden; }
      td.bar span { display: block; height: 100%; }
      .tag {
        display: inline-block;
        margin-left: 6px;
        padding: 0 6px;
        border-radius: 4px;
        background: #EEF1F6;
        color: #666;
        font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
        font-size: 11px;
      }
      span.method { font-family: Consolas, Menlo, monospace; font-size: 12.5px; }
      th[title] { cursor: help; }
      .flame { vertical-align: -2px; margin-right: 5px; }
      table.collapsed tr.more { display: none; }
      tr.show-more a { color: #0D2483; font-size: 12px; }
    CSS

    # Shows or hides the rows of a table that are beyond the first few.
    SCRIPT = <<-JS.freeze
      document.querySelectorAll('tr.show-more a').forEach(function (link) {
        link.addEventListener('click', function (event) {
          event.preventDefault();
          var collapsed = link.closest('table').classList.toggle('collapsed');
          link.textContent = collapsed ? link.dataset.more : 'Show fewer';
        });
      });
    JS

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
      @group_cache = {}
    end

    # @param [IO] output
    def print(output)
      collect
      body = <<-HTML
        <h2>Time by extension</h2>
        <div class="extensions">
        #{bar}
        </div>
        <div class="legend">
        #{legend}
        </div>
        <h2>Hot path</h2>
        #{hot_path_table}
        <h2>Slowest SketchUp API calls</h2>
        #{api_table}
      HTML
      output << page('SpeedUp summary', measure_mode(@result), body, style: STYLE, script: SCRIPT)
    end

    private

    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String]
    def group_of(method_info)
      @group_cache.fetch(method_info.full_name) {
        @group_cache[method_info.full_name] = @groups.group_of(method_info)
      }
    end

    def collect
      @total = 0.0
      @extensions = Hash.new(0.0)
      @api_calls = Hash.new { |hash, key| hash[key] = { time: 0.0, called: 0, block: false } }
      @result.threads.each { |thread|
        @total += thread.call_tree.total_time
        add_extension_times(thread.call_tree)
        thread.methods.each { |method_info|
          next unless group_of(method_info) == :sketchup

          method_info.call_trees.call_trees.each { |call_tree|
            add_api_call(method_info, call_tree)
          }
        }
      }
    end

    # Gives the time of every method to the extension whose code is nearest
    # above it in the call tree, or to other code. The time of a SketchUp API
    # or Ruby method goes to the extension that called it.
    #
    # @param [RubyProf::CallTree] root
    def add_extension_times(root)
      # A call tree can be as deep as the profiled code's recursion, so it is
      # walked without recursion.
      stack = [[root, nil]]
      until stack.empty?
        call_tree, extension = stack.pop
        group = group_of(call_tree.target)
        extension = group if @groups.extension?(group)
        @extensions[extension || :other] += call_tree.self_time
        call_tree.children.each { |child| stack << [child, extension] }
      end
    end

    # API calls from an extension's compiled code count too, without a line.
    #
    # @param [RubyProf::MethodInfo] method_info
    # @param [RubyProf::CallTree] call_tree
    def add_api_call(method_info, call_tree)
      caller_info, file, line = call_site(call_tree)
      return if caller_info.nil?

      api_call = @api_calls[[method_info.full_name, file, line, caller_info.full_name]]
      api_call[:time] += call_tree.self_time
      api_call[:called] += call_tree.called
      # An API method that ran a block, such as `Entities#each`, counts the
      # block's own time as its own.
      api_call[:block] ||= call_tree.children.any? { |child| same_file?(child.source_file, caller_info.source_file) }
    end

    # Finds the code a call was made from, which isn't Ruby or the SketchUp
    # API. A call made in a block, such as one given to `Array#each` or
    # `Entities#each`, was made from the method that contains the block. A
    # call the SketchUp API makes by itself, such as to an observer, wasn't
    # made from any code. ruby-prof gives such a call no file, or the name
    # of SketchUp's own code, such as `(eval at SketchUp:49)`.
    #
    # @param [RubyProf::CallTree] call_tree
    # @return [Array, nil] The calling method's info, and the file and line of
    #   the call.
    def call_site(call_tree)
      trees = [call_tree]
      caller_tree = call_tree.parent
      while caller_tree && %i[ruby sketchup].include?(group_of(caller_tree.target))
        trees << caller_tree
        caller_tree = caller_tree.parent
      end
      return nil if caller_tree.nil?

      caller_info = caller_tree.target
      by_sketchup = trees.each_cons(2).any? { |callee_tree, api_tree|
        group_of(api_tree.target) == :sketchup && !same_file?(callee_tree.source_file, caller_info.source_file)
      }
      return nil if by_sketchup

      sites = trees.map { |tree| [tree.source_file, tree.line] }
      file, line = sites.find { |site_file, _line| site_file == caller_info.source_file } || sites.last
      [caller_info, file, line]
    end

    # Calls from C code have no file. Code typed in the Ruby Console has a
    # name such as `(eval)` in place of a file.
    #
    # @param [String, nil] file
    # @param [String, nil] other_file
    # @return [Boolean]
    def same_file?(file, other_file)
      !file.to_s.empty? && file == other_file
    end

    # @return [Array<Hash>] `:name`, `:time` and `:color` of each extension,
    #   and of other code last.
    def segments
      names = (@extensions.keys - [:other]).sort_by { |name| -@extensions[name] }
      segments = names.each_with_index.map { |name, index|
        { name: name, time: @extensions[name], color: EXTENSION_COLORS[index % EXTENSION_COLORS.size] }
      }
      segments << { name: 'Other code', time: @extensions[:other], color: OTHER_COLOR } if @extensions.key?(:other)
      segments
    end

    # @return [String]
    def bar
      segments.reject { |segment| segment[:time] <= 0 }.map { |segment|
        width = @total > 0 ? 100 * segment[:time] / @total : 0
        title = "#{segment[:name]}: #{duration(segment[:time])}"
        label = width >= 12 ? "#{h(segment[:name])} · #{duration(segment[:time])}" : ''
        style = "width: #{format('%.3f', width)}%; background: #{segment[:color]}; " \
                "color: #{text_color(segment[:color])}"
        %(<div style="#{style}" title="#{h(title)}">#{label}</div>)
      }.join("\n")
    end

    # @return [String]
    def legend
      segments.map { |segment|
        %(<span><i style="background: #{segment[:color]}"></i>#{h(segment[:name])} ) +
          %(<b>#{duration(segment[:time])}</b> · #{h(percent(segment[:time], @total))}%</span>)
      }.join("\n")
    end

    # @return [String]
    def hot_path_table
      path, calls = hot_path
      return empty_table('Nothing was profiled.') if path.empty?

      rows = path.each_with_index.map { |(call, self_time), depth|
        hot_path_row(call, self_time, depth, hot: depth == path.size - 1)
      }
      calls.sort_by { |call| -total_time(call) }.first(MAX_HOT_CALLS).each { |call|
        _calls, self_time = calls_made(call)
        rows << hot_path_row(call, self_time, path.size)
      }
      table(['Method', '', 'Total %', 'Self %', 'Calls', 'Line'], rows)
    end

    # Follows the call that took the most time down the call tree, as long as
    # it took more than half of the time of the method that made it. The path
    # ends at a method that spends most of the time itself, or that splits it
    # among several calls.
    #
    # A call is the call trees of the calls one method made to another, which
    # ruby-prof records apart when they were made from different blocks.
    #
    # @return [Array] Each call on the path, from the top, with its method's
    #   own time, and the calls made by the last of them.
    def hot_path
      thread = @result.threads.max_by { |profiled_thread| profiled_thread.call_tree.total_time }
      return [[], []] if thread.nil?

      path = []
      call = [thread.call_tree]
      loop {
        calls, self_time = calls_made(call)
        path << [call, self_time]
        heaviest = calls.max_by { |made| total_time(made) }
        return [path, calls] if heaviest.nil? || total_time(heaviest) <= total_time(call) / 2

        call = heaviest
      }
    end

    # Returns the calls a method made. The calls made by the blocks it gave to
    # Ruby and SketchUp API methods, such as `Array#each`, take the place of
    # those methods. The rest of their time, including the calls they make
    # themselves, counts as the method's own.
    #
    # @param [Array<RubyProf::CallTree>] call The call trees of one method.
    # @return [Array] The calls, each an array of call trees, and the method's
    #   own time.
    def calls_made(call)
      file = call.first.target.source_file
      self_time = call.sum(&:self_time)
      calls = []
      stack = call.flat_map(&:children)
      until stack.empty?
        child = stack.pop
        unless ran_block?(child, file)
          calls << child
          next
        end

        self_time += child.self_time
        child.children.each { |grandchild|
          if same_file?(grandchild.source_file, file) || ran_block?(grandchild, file)
            stack << grandchild
          else
            self_time += grandchild.total_time
          end
        }
      end
      [calls.group_by { |call_tree| call_tree.target.full_name }.values, self_time]
    end

    # Whether a Ruby or SketchUp API method ran a block written in a file.
    # Some run it from another Ruby method, as `Enumerable#find` does from
    # `Array#each`.
    #
    # @param [RubyProf::CallTree] call_tree
    # @param [String, nil] file
    # @return [Boolean]
    def ran_block?(call_tree, file)
      return false if file.to_s.empty?

      stack = [call_tree]
      until stack.empty?
        node = stack.pop
        next unless %i[ruby sketchup].include?(group_of(node.target))
        return true if node.children.any? { |child| child.source_file == file }

        stack.concat(node.children)
      end
      false
    end

    # @param [Array<RubyProf::CallTree>] call
    # @return [Float]
    def total_time(call)
      call.sum(&:total_time)
    end

    # The line shown is that of the call tree that took the most time.
    #
    # @param [Array<RubyProf::CallTree>] call
    # @param [Float] self_time
    # @param [Integer] depth
    # @param [Boolean] hot Whether the hot path ends here.
    # @return [String]
    def hot_path_row(call, self_time, depth, hot: false)
      target = call.first.target
      label = group_of(target) == :global ? '<span class="muted">Profiled block</span>' : short_name(target.full_name)
      _caller_info, file, line = call_site(call.max_by(&:total_time))
      link = file.to_s.empty? ? '' : source_link(file, line)
      <<-HTML
        <tr>
          <td class="method" style="padding-left: #{12 + (depth * 16)}px">#{FLAME if hot}#{label}</td>
          <td class="bar">#{bar_cell(100.0 * total_time(call) / @total)}</td>
          <td class="number">#{h(percent(total_time(call), @total))}</td>
          <td class="number">#{h(percent(self_time, @total))}</td>
          <td class="number">#{call.sum(&:called)}</td>
          <td>#{link}</td>
        </tr>
      HTML
    end

    # @return [String]
    def api_table
      calls = @api_calls.sort_by { |_key, call| -call[:time] }.first(MAX_API_CALLS)
      return empty_table('No SketchUp API calls.') if calls.empty?

      rows = calls.each_with_index.map { |((name, file, line, caller_name), call), index|
        tag = call[:block] ? BLOCK_TAG : ''
        per_call = call[:called] > 0 ? duration(call[:time] / call[:called]) : ''
        css_class = index >= SHOWN_API_CALLS ? ' class="more"' : ''
        <<-HTML
          <tr#{css_class}>
            <td class="method">#{short_name(name)}#{tag}</td>
            <td class="bar">#{bar_cell(100.0 * call[:time] / @total)}</td>
            <td class="number">#{duration(call[:time])}</td>
            <td class="number">#{h(percent(call[:time], @total))}</td>
            <td class="number">#{call[:called]}</td>
            <td class="number">#{per_call}</td>
            <td>#{caller_html(caller_name, file, line)}</td>
          </tr>
        HTML
      }
      headings = ['Method', '', 'Time', '%', 'Calls', 'Per call', 'Called from']
      hidden = calls.size - SHOWN_API_CALLS
      return table(headings, rows) if hidden <= 0

      more = "Show #{hidden} more"
      link = %(<a href="#" data-more="#{more}">#{more}</a>)
      rows << %(<tr class="show-more"><td colspan="#{headings.size}">#{link}</td></tr>)
      table(headings, rows, css_class: 'collapsed')
    end

    # @param [String] caller_name
    # @param [String] file
    # @param [Integer] line
    # @return [String]
    def caller_html(caller_name, file, line)
      group = @group_cache[caller_name]
      link = file.to_s.empty? ? '' : "#{source_link(file, line)} "
      return %(#{link}<span class="muted">in the profiled block</span>) if group == :global

      extension = @groups.extension?(group) ? %( <span class="muted">· #{h(group)}</span>) : ''
      %(#{link}<span class="muted">in</span> <span class="method">#{short_name(caller_name)}</span>#{extension})
    end

    # Returns a method's name without its namespace, such as `Mesh#update` for
    # `Foo::Bar::Mesh#update`, with the full name as a tooltip.
    #
    # @param [String] full_name
    # @return [String]
    def short_name(full_name)
      name = method_name(full_name)
      %(<span title="#{h(name)}">#{h(name.sub(/\A(?:\w+::)+/, ''))}</span>)
    end

    # Returns a bar whose colour is hotter the larger the share is.
    #
    # @param [Float] share A percentage.
    # @return [String]
    def bar_cell(share)
      share = share.finite? ? share.clamp(0.0, 100.0) : 0.0
      %(<div><span style="width: #{format('%.1f', share)}%; background: #{heat_color(share)}"></span></div>)
    end

    # Returns a colour that is hotter the larger a share is.
    #
    # @param [Float] share A percentage.
    # @return [String]
    def heat_color(share)
      upper = HEAT_COLORS.index { |stop, _color| stop > share }
      return HEAT_COLORS.last[1] if upper.nil?

      (low, low_color), (high, high_color) = HEAT_COLORS[upper - 1], HEAT_COLORS[upper]
      blend(low_color, high_color, (share - low) / (high - low))
    end

    # @param [String] color1 A colour such as `#FAC775`.
    # @param [String] color2
    # @param [Float] amount How much of the second colour, from 0 to 1.
    # @return [String]
    def blend(color1, color2, amount)
      channels = [color1, color2].map { |color| color.delete('#').scan(/../).map { |hex| hex.to_i(16) } }
      mixed = channels[0].zip(channels[1]).map { |from, to| (from + ((to - from) * amount)).round }
      "##{mixed.map { |channel| channel.to_s(16).rjust(2, '0') }.join.upcase}"
    end

    # @param [Array<String>] headings
    # @param [Array<String>] rows
    # @param [String, nil] css_class
    # @return [String]
    def table(headings, rows, css_class: nil)
      cells = headings.map { |heading|
        number = NUMBER_HEADINGS.include?(heading) ? ' class="number"' : ''
        title = HEADING_TITLES[heading] ? %( title="#{h(HEADING_TITLES[heading])}") : ''
        "<th#{number}#{title}>#{heading}</th>"
      }
      table_class = css_class ? %( class="#{css_class}") : ''
      "<table#{table_class}><tr>#{cells.join}</tr>#{rows.join}</table>"
    end

    # @param [String] message
    # @return [String]
    def empty_table(message)
      %(<table><tr><td class="empty">#{h(message)}</td></tr></table>)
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

  end # class

end # module
