require 'speedup/method_groups'
require 'speedup/report_page'

module SpeedUp

  # Lists each extension's slowest methods, and the methods that extension
  # code calls most often.
  class ExtensionsPrinter

    include ReportPage

    MAX_METHODS = 15
    MAX_CALLEES = 10
    MAX_MOST_CALLED = 20

    BAR_COLOR = '#7F77DD'.freeze

    STYLE = <<-CSS.freeze
      h2 .muted { font-weight: normal; font-size: 13px; margin-left: 0.5rem; }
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
      p.note { color: #888; font-size: 12px; margin-top: 1.5rem; }
    CSS

    SCRIPT = <<-JS.freeze
      for (const row of document.querySelectorAll('tr.main')) {
        row.addEventListener('click', (event) => {
          if (!event.target.closest('a')) {
            row.parentNode.classList.toggle('open');
          }
        });
      }
    JS

    # @param [RubyProf::Profile] result
    def initialize(result)
      @result = result
      @groups = MethodGroups.new
      @group_cache = {}
    end

    # @param [IO] output
    def print(output)
      collect
      sections = @extensions.sort_by { |_name, extension| -extension[:time] }.map { |name, extension|
        <<-HTML
        <h2>#{h(name)} <span class="muted">#{duration(extension[:time])} · #{h(percent(extension[:time], @total))}%</span></h2>
        #{methods_table(extension[:methods].values)}
        HTML
      }
      sections << '<table><tr><td class="empty">No extension code ran.</td></tr></table>' if sections.empty?
      body = <<-HTML
        #{sections.join}
        <h2>Most called from extensions</h2>
        #{most_called_table}
        <p class="note">Calls to the same method from the same caller are recorded together, so the line shown is where the first of them was made.</p>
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

    def collect
      @total = @result.threads.map { |thread| thread.call_tree.total_time }.inject(0.0, :+)
      @extensions = {}
      @most_called = Hash.new { |hash, key| hash[key] = { time: 0.0, called: 0 } }
      @result.threads.each { |thread|
        thread.methods.each { |method_info|
          add_most_called(method_info)
          group = group_of(method_info)
          add_method(group, method_info) if @groups.extension?(group)
        }
      }
    end

    # @param [String] group
    # @param [RubyProf::MethodInfo] method_info
    def add_method(group, method_info)
      extension = @extensions[group] ||= { time: 0.0, methods: {} }
      method = extension[:methods][method_info.full_name] ||= {
        name: method_info.full_name,
        file: method_info.source_file,
        line: method_info.line,
        time: 0.0,
        called: 0,
        callees: Hash.new { |hash, key| hash[key] = { time: 0.0, called: 0 } },
      }
      method[:called] += method_info.called
      method_info.call_trees.call_trees.each { |call_tree|
        extension[:time] += call_tree.total_time unless ancestor?(call_tree) { |target| group_of(target) == group }
        next if ancestor?(call_tree) { |target| target.full_name == method_info.full_name }

        method[:time] += call_tree.total_time
        add_callees(method[:callees], call_tree, method_info)
      }
    end

    # Adds the methods a call made, with those of the calls it made to itself.
    #
    # @param [Hash] callees
    # @param [RubyProf::CallTree] call_tree
    # @param [RubyProf::MethodInfo] method_info
    def add_callees(callees, call_tree, method_info)
      call_tree.children.each { |child|
        if child.target.full_name == method_info.full_name
          add_callees(callees, child, method_info)
        else
          callee = callees[[child.target.full_name, child.source_file, child.line]]
          callee[:time] += child.total_time
          callee[:called] += child.called
        end
      }
    end

    # Counts a call for the extension method it was made from. A call made in
    # a block, such as one given to `Array#each` or `Entities#each`, counts for
    # the extension method that contains the block. A call the SketchUp API
    # makes by itself, such as to an observer, doesn't count. ruby-prof gives
    # such a call no file.
    #
    # @param [RubyProf::MethodInfo] method_info
    def add_most_called(method_info)
      return if group_of(method_info) == :global

      method_info.call_trees.call_trees.each { |call_tree|
        sites = [[call_tree.source_file, call_tree.line]]
        callee_tree = call_tree
        caller_tree = call_tree.parent
        while caller_tree && passes_call?(caller_tree, callee_tree)
          sites << [caller_tree.source_file, caller_tree.line]
          callee_tree = caller_tree
          caller_tree = caller_tree.parent
        end
        next unless caller_tree && @groups.extension?(group_of(caller_tree.target))

        caller_info = caller_tree.target
        file, line = sites.find { |site_file, _line| site_file == caller_info.source_file } || sites.last
        call = @most_called[[method_info.full_name, caller_info.full_name, file, line]]
        call[:time] += call_tree.total_time
        call[:called] += call_tree.called
      }
    end

    # Whether a call that a Ruby or SketchUp method made on behalf of the code
    # that called it, by running a block, counts for that code.
    #
    # @param [RubyProf::CallTree] caller_tree
    # @param [RubyProf::CallTree] callee_tree
    # @return [Boolean]
    def passes_call?(caller_tree, callee_tree)
      case group_of(caller_tree.target)
      when :ruby then true
      when :sketchup then !callee_tree.source_file.to_s.empty?
      else false
      end
    end

    # @param [RubyProf::CallTree] call_tree
    # @yieldparam [RubyProf::MethodInfo] target
    # @return [Boolean] Whether a caller further up the call tree matches.
    def ancestor?(call_tree)
      caller_tree = call_tree.parent
      while caller_tree
        return true if yield(caller_tree.target)

        caller_tree = caller_tree.parent
      end
      false
    end

    # @param [Array<Hash>] methods
    # @return [String]
    def methods_table(methods)
      methods = methods.sort_by { |method| -method[:time] }
      longest = methods.first[:time]
      items = methods.first(MAX_METHODS).map { |method|
        callees = method[:callees].sort_by { |_key, callee| -callee[:time] }
        details = callees.first(MAX_CALLEES).map { |(name, file, line), callee|
          label = "#{h(method_name(name))}#{location(file, line, 'at')}"
          row(label, callee, longest, 'detail')
        }
        details << more_row(callees.size - MAX_CALLEES) if callees.size > MAX_CALLEES
        <<-HTML
        <tbody>
          #{row("#{h(method_name(method[:name]))}#{location(method[:file], method[:line])}", method, longest, 'main')}
          #{details.join}
        </tbody>
        HTML
      }
      items << "<tbody>#{more_row(methods.size - MAX_METHODS, '')}</tbody>" if methods.size > MAX_METHODS
      table('Method', items)
    end

    # @return [String]
    def most_called_table
      calls = @most_called.sort_by { |_key, call| -call[:called] }.first(MAX_MOST_CALLED)
      return '<table><tr><td class="empty">Extension code made no calls.</td></tr></table>' if calls.empty?

      longest = calls.map { |_key, call| call[:time] }.max
      items = calls.map { |(name, caller_name, file, line), call|
        label = %(#{h(method_name(name))} <span class="muted">from</span> ) +
                "#{h(method_name(caller_name))}#{location(file, line)}"
        "<tbody>#{row(label, call, longest, '')}</tbody>"
      }
      table('Method', items)
    end

    # Code written in C or C++ has no file.
    #
    # @param [String, nil] file
    # @param [Integer] line
    # @param [String, nil] preposition
    # @return [String]
    def location(file, line, preposition = nil)
      return '' if file.to_s.empty?

      prefix = preposition ? %( <span class="muted">#{preposition}</span>) : ''
      "#{prefix} #{source_link(file, line)}"
    end

    # @param [String] label HTML.
    # @param [Hash] figures `:time` and `:called`.
    # @param [Float] longest The time of the longest bar.
    # @param [String] css_class `main` for a method that expands to show its
    #   callees, `detail` for a callee, or empty.
    # @return [String]
    def row(label, figures, longest, css_class)
      time = figures[:time]
      called = figures[:called]
      width = longest > 0 ? 100 * time / longest : 0
      opacity = css_class == 'detail' ? 0.5 : 1
      per_call = called > 0 ? duration(time / called) : ''
      <<-HTML
        <tr class="#{css_class}">
          <td class="method">#{label}</td>
          <td class="bar"><div><span style="width: #{format('%.1f', width)}%; background: #{BAR_COLOR}; opacity: #{opacity}"></span></div></td>
          <td class="number">#{duration(time)}</td>
          <td class="number">#{h(percent(time, @total))}</td>
          <td class="number">#{called}</td>
          <td class="number">#{per_call}</td>
        </tr>
      HTML
    end

    # @param [Integer] count
    # @param [String] css_class
    # @return [String]
    def more_row(count, css_class = 'detail')
      %(<tr class="#{css_class}"><td class="muted" colspan="6">#{count} more</td></tr>)
    end

    # @param [String] heading
    # @param [Array<String>] items
    # @return [String]
    def table(heading, items)
      <<-HTML
      <table>
        <thead>
          <tr>
            <th>#{heading}</th>
            <th></th>
            <th class="number">Total</th>
            <th class="number">%</th>
            <th class="number">Calls</th>
            <th class="number">Per call</th>
          </tr>
        </thead>
        #{items.join}
      </table>
      HTML
    end

  end # class

end # module
