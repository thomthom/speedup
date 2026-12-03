require 'speedup/method_groups'
require 'speedup/report_page'

module SpeedUp

  # Ranks extension methods by how much SketchUp API time they cause.
  #
  # Only the API's self time is counted, so an API call made from inside
  # another, through an observer for instance, isn't counted twice.
  class ExtensionsPrinter

    include ReportPage

    VIEWS = %w[extension api].freeze

    HEADING_TITLES = {
      'Direct' => 'From calls made in the method itself',
      'Total' => 'Including the methods it calls',
    }.freeze

    MAX_PARTS = 10
    MAX_CHAINS = 5
    MAX_CHAIN_LENGTH = 6

    BAR_COLOR = '#7F77DD'.freeze
    API_BAR_COLOR = '#F0997B'.freeze

    STYLE = <<-CSS.freeze
      .views { display: inline-flex; background: #E6EAF2; border-radius: 6px; padding: 2px; margin-bottom: 0.75rem; }
      .views button {
        font: inherit;
        font-size: 13px;
        padding: 5px 12px;
        border: 0;
        border-radius: 5px;
        background: transparent;
        color: #555;
        cursor: pointer;
      }
      .views button[aria-pressed="true"] { background: #fff; color: #0D2483; font-weight: 600; }
      th.group { text-align: center; padding-bottom: 0; border-bottom: 1px solid #DDE6F0; }
      [hidden] { display: none; }
      tr.main { cursor: pointer; }
      tr.main:hover td { background: #F8FAFD; }
      tr.main td.method::before { content: "\\25B8"; color: #999; display: inline-block; width: 1.1em; }
      tbody.open tr.main td.method::before { content: "\\25BE"; }
      tr.detail { display: none; }
      tbody.open tr.detail { display: table-row; }
      tr.detail td { background: #FBFCFE; border-top-color: #F3F5F9; font-size: 12px; }
      tr.detail td.method { padding-left: 2.25rem; }
      td.bar { width: 140px; }
      td.bar div { height: 8px; margin-top: 5px; background: #EEF1F6; border-radius: 2px; overflow: hidden; }
      td.bar span { display: block; height: 100%; }
      .chain { margin-top: 3px; color: #888; }
    CSS

    SCRIPT = <<-JS.freeze
      function showView(view) {
        for (const button of document.querySelectorAll('.views button')) {
          button.setAttribute('aria-pressed', button.dataset.view === view);
        }
        for (const section of document.querySelectorAll('section[data-view]')) {
          section.hidden = section.dataset.view !== view;
        }
      }

      for (const button of document.querySelectorAll('.views button')) {
        button.addEventListener('click', () => {
          showView(button.dataset.view);
          if (window.parent !== window && window.parent.sketchup) {
            window.parent.sketchup.select_extensions_view(button.dataset.view);
          }
        });
      }

      for (const row of document.querySelectorAll('tr.main')) {
        row.addEventListener('click', (event) => {
          if (!event.target.closest('a')) {
            row.parentNode.classList.toggle('open');
          }
        });
      }
    JS

    # @param [RubyProf::Profile] result
    # @param [String] view The view to show first, `extension` or `api`.
    def initialize(result, view: 'extension')
      @result = result
      @view = VIEWS.include?(view) ? view : VIEWS.first
      @groups = MethodGroups.new
      @group_cache = {}
    end

    # @param [IO] output
    def print(output)
      collect
      hidden = ->(view) { @view == view ? nil : ' hidden' }
      body = <<-HTML
        <div class="views">
          <button data-view="extension" aria-pressed="#{@view == 'extension'}">Extension methods</button>
          <button data-view="api" aria-pressed="#{@view == 'api'}">SketchUp methods</button>
        </div>
        <section data-view="extension"#{hidden.call('extension')}>
          #{extension_table}
        </section>
        <section data-view="api"#{hidden.call('api')}>
          #{api_table}
        </section>
      HTML
      output << page('SpeedUp extensions', measure_mode(@result), body, style: STYLE, script: SCRIPT)
    end

    private

    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String]
    def group_of(method_info)
      @group_cache.fetch(method_info.full_name) {
        @group_cache[method_info.full_name] = @groups.group_of(method_info)
      }
    end

    # @param [RubyProf::MethodInfo] method_info
    def extension?(method_info)
      group_of(method_info).is_a?(String)
    end

    def collect
      @total = 0.0
      @calls = Hash.new(0)
      @extension_methods = {}
      @api_methods = {}
      @result.threads.each { |thread|
        thread.methods.each { |method_info|
          @total += method_info.self_time
          @calls[method_info.full_name] += method_info.called
          next unless group_of(method_info) == :sketchup

          api_method = @api_methods[method_info.full_name] ||= {
            name: method_info.full_name,
            self_time: 0.0,
            chains: Hash.new { |hash, key| hash[key] = { time: 0.0, called: 0 } },
          }
          api_method[:self_time] += method_info.self_time
          method_info.call_trees.call_trees.each { |call_tree|
            frames = extension_frames(call_tree)
            add_to_extension_methods(method_info, call_tree, frames)
            chain = api_method[:chains][collapse(frames)]
            chain[:time] += call_tree.self_time
            chain[:called] += call_tree.called
          }
        }
      }
    end

    # Returns the extension methods on the call's stack, innermost first, each
    # with the line it made the call from. A call made in a block is placed on
    # the line in the block, not on the `each` or `times` that runs it.
    #
    # @param [RubyProf::CallTree] call_tree
    # @return [Array<Hash>] Each frame's `:method_info`, `:file` and `:line`.
    def extension_frames(call_tree)
      frames = []
      sites = [[call_tree.source_file, call_tree.line]]
      caller_tree = call_tree.parent
      while caller_tree
        method_info = caller_tree.target
        if extension?(method_info)
          site = sites.find { |file, _line| file == method_info.source_file } || sites.last
          frames << { method_info: method_info, file: site[0], line: site[1] }
          sites = []
        end
        sites << [caller_tree.source_file, caller_tree.line]
        caller_tree = caller_tree.parent
      end
      frames
    end

    # A recursive method is on the stack more than once, but gets the time
    # once.
    #
    # @param [RubyProf::MethodInfo] api_method_info
    # @param [RubyProf::CallTree] call_tree
    # @param [Array<Hash>] frames
    def add_to_extension_methods(api_method_info, call_tree, frames)
      counted = {}
      frames.each_with_index { |frame, index|
        method_info = frame[:method_info]
        name = method_info.full_name
        next if counted[name]

        counted[name] = true
        method = @extension_methods[name] ||= {
          name: name,
          file: method_info.source_file,
          line: method_info.line,
          time: 0.0,
          direct_time: 0.0,
          parts: Hash.new { |hash, key| hash[key] = { time: 0.0, called: 0 } },
        }
        method[:time] += call_tree.self_time
        method[:direct_time] += call_tree.self_time if index.zero?
        via = index > 0 ? frames[index - 1][:method_info].full_name : nil
        part = method[:parts][[api_method_info.full_name, frame[:file], frame[:line], via]]
        part[:time] += call_tree.self_time
        part[:called] += call_tree.called
      }
    end

    # Merges the frames of a recursive method into one, with a count.
    #
    # @param [Array<Hash>] frames
    # @return [Array<Array>] `[name, file, line, count]` for each frame.
    def collapse(frames)
      frames.each_with_object([]) { |frame, chain|
        name = frame[:method_info].full_name
        if chain.last && chain.last[0] == name
          chain.last[3] += 1
        else
          chain << [name, frame[:file], frame[:line], 1]
        end
      }
    end

    # @return [String]
    def extension_table
      methods = @extension_methods.values.sort_by { |method| -method[:time] }
      return empty_table('No extension called the SketchUp API.') if methods.empty?

      @bar = { longest: methods.first[:time], color: BAR_COLOR }
      items = methods.map { |method|
        parts = method[:parts].sort_by { |_key, part| -part[:time] }
        details = parts.first(MAX_PARTS).map { |(api_name, file, line, via), part|
          via_text = via ? %( <span class="muted">via #{h(method_name(via))}</span>) : ''
          label = %(#{h(method_name(api_name))} <span class="muted">at</span> #{source_link(file, line)}#{via_text})
          detail_row(label, part.merge(direct: via ? '' : part[:time]))
        }
        details << more_row(parts.size - MAX_PARTS, 6) if parts.size > MAX_PARTS
        location = method[:file] ? " #{source_link(method[:file], method[:line])}" : ''
        row = { time: method[:time], direct: method[:direct_time], called: @calls[method[:name]] }
        item("#{h(method_name(method[:name]))}#{location}", row, details)
      }
      table(%w[Method Direct Total], items, group: 'SketchUp API time')
    end

    # @return [String]
    def api_table
      methods = @api_methods.values.sort_by { |method| -method[:self_time] }
      return empty_table('No SketchUp API calls.') if methods.empty?

      @bar = { longest: methods.first[:self_time], color: API_BAR_COLOR }
      items = methods.map { |method|
        chains = method[:chains].sort_by { |_chain, figures| -figures[:time] }
        details = chains.first(MAX_CHAINS).map { |chain, figures|
          detail_row(chain_html(chain), figures)
        }
        details << more_row(chains.size - MAX_CHAINS, 5) if chains.size > MAX_CHAINS
        row = { time: method[:self_time], called: @calls[method[:name]] }
        item(h(method_name(method[:name])), row, details)
      }
      table(['SketchUp method', 'Self time'], items)
    end

    # @param [Array<Array>] chain
    # @return [String]
    def chain_html(chain)
      return '<span class="muted">Not called from an extension</span>' if chain.empty?

      frames = chain.map { |name, file, line, count|
        repeat = count > 1 ? %( <span class="muted">× #{count}</span>) : ''
        "#{h(method_name(name))} #{source_link(file, line)}#{repeat}"
      }
      callers = frames.drop(1)
      callers = callers.first(MAX_CHAIN_LENGTH) + ['…'] if callers.size > MAX_CHAIN_LENGTH
      html = frames.first
      html += %(<div class="chain">← #{callers.join(' ← ')}</div>) unless callers.empty?
      html
    end

    # @param [String] label HTML.
    # @param [Hash] row `:time`, `:called` and, in the extension table,
    #   `:direct`.
    # @param [Array<String>] details
    # @return [String]
    def item(label, row, details)
      <<-HTML
      <tbody class="item">
        <tr class="main">
          <td class="method">#{label}</td>
          #{figures(row)}
        </tr>
        #{details.join}
      </tbody>
      HTML
    end

    # @param [String] label HTML.
    # @param [Hash] row
    # @return [String]
    def detail_row(label, row)
      <<-HTML
        <tr class="detail">
          <td class="method">#{label}</td>
          #{figures(row, 0.5)}
        </tr>
      HTML
    end

    # @param [Integer] count
    # @param [Integer] columns
    # @return [String]
    def more_row(count, columns)
      %(<tr class="detail"><td class="method muted" colspan="#{columns}">#{count} more</td></tr>)
    end

    # @param [Hash] row
    # @param [Float] opacity
    # @return [String]
    def figures(row, opacity = 1)
      time = row[:time]
      width = @bar[:longest] > 0 ? 100 * time / @bar[:longest] : 0
      bar = %(<span style="width: #{format('%.1f', width)}%; background: #{@bar[:color]}; opacity: #{opacity}"></span>)
      direct = row[:direct]
      direct_cell = ''
      direct_cell = %(<td class="number">#{duration(direct) if direct.is_a?(Float)}</td>) if row.key?(:direct)
      <<-HTML
        <td class="bar"><div>#{bar}</div></td>
        #{direct_cell}
        <td class="number">#{duration(time)}</td>
        <td class="number">#{h(percent(time, @total))}</td>
        <td class="number">#{row[:called]}</td>
      HTML
    end

    # @param [Array<String>] headings The method column, then the time
    #   columns.
    # @param [Array<String>] items
    # @param [String, nil] group A heading over the time columns.
    # @return [String]
    def table(headings, items, group: nil)
      name_heading, *time_headings = headings
      time_cells = time_headings.map { |heading|
        title = HEADING_TITLES[heading]
        %(<th class="number"#{%( title="#{title}") if title}>#{heading}</th>)
      }.join
      group_row = ''
      if group
        group_row = %(<tr><th colspan="2"></th><th class="group" colspan="#{time_headings.size}">) +
                    %(#{group}</th><th colspan="2"></th></tr>)
      end
      <<-HTML
      <table>
        <thead>
          #{group_row}
          <tr>
            <th>#{name_heading}</th>
            <th></th>
            #{time_cells}
            <th class="number">%</th>
            <th class="number">Calls</th>
          </tr>
        </thead>
        #{items.join}
      </table>
      HTML
    end

    # @param [String] message
    # @return [String]
    def empty_table(message)
      %(<table><tr><td class="empty">#{h(message)}</td></tr></table>)
    end

  end # class

end # module
