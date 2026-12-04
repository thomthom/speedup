require 'speedup/report_page'

module SpeedUp

  # Writes the Summary report, which shows the figures of a {Summary}.
  class SummaryPrinter

    include ReportPage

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

    # @param [Summary] summary
    def initialize(summary)
      @summary = summary
      @total = summary.total
    end

    # @param [IO] output
    def print(output)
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
      output << page('SpeedUp summary', @summary.measure_mode, body, style: STYLE, script: SCRIPT)
    end

    private

    # @return [Array<Hash>] `:name`, `:time` and `:color` of each extension,
    #   and of other code last.
    def segments
      extensions = @summary.extensions.select { |extension| extension[:name] }
      segments = extensions.each_with_index.map { |extension, index|
        color = EXTENSION_COLORS[index % EXTENSION_COLORS.size]
        { name: extension[:name], time: extension[:time], color: color }
      }
      other = @summary.extensions.find { |extension| extension[:name].nil? }
      segments << { name: 'Other code', time: other[:time], color: OTHER_COLOR } if other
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
      return empty_table('Nothing was profiled.') if @summary.hot_path.empty?

      rows = @summary.hot_path.map { |row| hot_path_row(row) }
      table(['Method', '', 'Total %', 'Self %', 'Calls', 'Line'], rows)
    end

    # @param [Hash] row
    # @return [String]
    def hot_path_row(row)
      label = row[:method] ? short_name(row[:method]) : '<span class="muted">Profiled block</span>'
      link = row[:file].to_s.empty? ? '' : source_link(row[:file], row[:line])
      <<-HTML
        <tr>
          <td class="method" style="padding-left: #{12 + (row[:depth] * 16)}px">#{FLAME if row[:hot]}#{label}</td>
          <td class="bar">#{bar_cell(100.0 * row[:time] / @total)}</td>
          <td class="number">#{h(percent(row[:time], @total))}</td>
          <td class="number">#{h(percent(row[:self_time], @total))}</td>
          <td class="number">#{row[:calls]}</td>
          <td>#{link}</td>
        </tr>
      HTML
    end

    # @return [String]
    def api_table
      calls = @summary.api_calls
      return empty_table('No SketchUp API calls.') if calls.empty?

      rows = calls.each_with_index.map { |call, index|
        tag = call[:ran_block] ? BLOCK_TAG : ''
        per_call = call[:calls] > 0 ? duration(call[:time] / call[:calls]) : ''
        css_class = index >= SHOWN_API_CALLS ? ' class="more"' : ''
        <<-HTML
          <tr#{css_class}>
            <td class="method">#{short_name(call[:method])}#{tag}</td>
            <td class="bar">#{bar_cell(100.0 * call[:time] / @total)}</td>
            <td class="number">#{duration(call[:time])}</td>
            <td class="number">#{h(percent(call[:time], @total))}</td>
            <td class="number">#{call[:calls]}</td>
            <td class="number">#{per_call}</td>
            <td>#{caller_html(call)}</td>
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

    # @param [Hash] call
    # @return [String]
    def caller_html(call)
      link = call[:file].to_s.empty? ? '' : "#{source_link(call[:file], call[:line])} "
      return %(#{link}<span class="muted">in the profiled block</span>) if call[:caller].nil?

      extension = call[:caller_extension] ? %( <span class="muted">· #{h(call[:caller_extension])}</span>) : ''
      %(#{link}<span class="muted">in</span> <span class="method">#{short_name(call[:caller])}</span>#{extension})
    end

    # Returns a method's name without its namespace, such as `Mesh#update` for
    # `Foo::Bar::Mesh#update`, with the full name as a tooltip.
    #
    # @param [String] name
    # @return [String]
    def short_name(name)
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
