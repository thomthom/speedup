require 'cgi'
require 'fileutils'
require 'set'
require 'uri'

require 'speedup/os'
require 'speedup/settings'


module SpeedUp

  # The editor command that is used until the user sets one. On macOS,
  # SketchUp doesn't have `/usr/local/bin` in its `PATH`, where VS Code
  # installs `code`, so the command inside the application is used.
  mac_vs_code = '"/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"'
  vs_code = IS_MAC ? mac_vs_code : 'code'
  DEFAULT_EDITOR_COMMAND = %(#{vs_code} --goto "{file}:{line}").freeze

  # @return [String]
  def self.editor_command
    self.read_setting('editor_command', DEFAULT_EDITOR_COMMAND)
  end

  # @param [String] value
  def self.editor_command=(value)
    self.write_setting('editor_command', value)
  end

  # Asks for the editor command. An empty command resets it to the default.
  def self.prompt_editor_command
    prompts = ['Editor command ({file} and {line} are replaced)']
    result = UI.inputbox(prompts, [self.editor_command], 'SpeedUp Editor')
    return if result.nil?

    command = result.first.strip
    self.editor_command = command.empty? ? nil : command
  end

  # Splits a command into the program and its arguments. Double quotes group
  # words. Backslashes are kept as they are, because they separate folders in
  # Windows paths.
  #
  # @param [String] command
  # @return [Array<String>]
  def self.split_command(command)
    command.scan(/"([^"]*)"|(\S+)/).map { |quoted, plain| quoted || plain }
  end

  # Opens a source file from a link in the profiling reports in the editor.
  #
  # @param [String] href The link as ruby-prof writes it, such as
  #   `file://C:/path/file.rb#12`.
  def self.open_in_editor(href)
    path, line = href.sub(%r{\Afile://}, '').split('#', 2)
    # Browsers add a slash before a Windows drive letter.
    path = path.sub(%r{\A/(?=[A-Za-z]:)}, '')
    unless File.file?(path)
      puts "SpeedUp can't open #{path}, because it isn't a file."
      return
    end
    arguments = self.split_command(self.editor_command).map { |argument|
      argument.gsub('{file}', path).gsub('{line}', line.to_s)
    }
    if arguments.empty?
      puts "SpeedUp can't open #{path}, because the editor command is empty."
      return
    end
    puts arguments.inspect if self.verbose?
    # The program is run without a shell, so that characters such as `&` in
    # the path aren't interpreted. Passing it as `[program, program]` keeps
    # Ruby from using a shell when there are no arguments. The editor is
    # started without waiting for it, because some editors run until they are
    # closed, and SketchUp would be frozen until then.
    program = arguments.shift
    Process.detach(Process.spawn([program, program], *arguments))
  rescue SystemCallError => error
    puts "SpeedUp was unable to run the editor command: #{error.message}"
  end

  # Returns how many percent of the results window's width the graph report
  # takes.
  #
  # @return [Integer]
  def self.results_split
    self.read_setting('results_split', 60)
  end

  # @param [Numeric] percent
  def self.results_split=(percent)
    self.write_setting('results_split', [[percent.round, 10].max, 90].min)
  end

  # Returns the id of the report the user last picked in the results window.
  #
  # @return [String]
  def self.results_report
    self.read_setting('results_report', 'summary')
  end

  # @param [String] report_id
  def self.results_report=(report_id)
    self.write_setting('results_report', report_id)
  end

  # Shows the profiling reports. HtmlDialog shows one report at a time, with
  # a selector at the top. WebDialog, in SketchUp 2014–2016, shows the graph
  # and the call stack side by side, because its Internet Explorer can't
  # show the newer page well.
  #
  # @param [Array<Hash>] reports Each report's `:id`, `:label` and `:path`.
  # @param [Float] total_time How long the profiled code ran, in seconds.
  # @param [String] folder The folder of the profile run, which is removed when
  #   the window closes.
  #
  # `UI::HtmlDialog` is only used where `defined?` finds it.
  # rubocop:disable SketchupSuggestions/Compatibility
  def self.show_results(reports, total_time, folder)
    if defined?(UI::HtmlDialog)
      html = self.selector_html(reports, total_time)
    else
      path = ->(report_id) { reports.find { |report| report[:id] == report_id }[:path] }
      html = self.frameset_html(path.call('graph'), path.call('call_stack'))
    end
    page = File.join(folder, 'profup-report.html')
    File.write(page, html)

    # The preferences key changed with the default size, so that the new
    # default is used instead of a size saved by an earlier SpeedUp.
    options = {
      dialog_title: 'Profiling Results',
      preferences_key: 'SpeedUpProfilingResults',
      scrollable: true,
      resizable: true,
      width: 1200,
      height: 800,
      left: 100,
      top: 100,
    }
    # SketchUp remembers the window's size and position under the preferences
    # key. The selected report and the split between the frames are saved by
    # SpeedUp.
    callbacks = {
      'open_file' => ->(href) { self.open_in_editor(href) },
      'select_report' => ->(id) { self.results_report = id.to_s },
      'save_split' => ->(percent) { self.results_split = percent.to_f },
    }
    @windows ||= Set.new
    if defined?(UI::HtmlDialog)
      window = UI::HtmlDialog.new(options)
      callbacks.each { |name, callback|
        window.add_action_callback(name) { |_context, value| callback.call(value) }
      }
      window.set_on_closed { self.results_closed(window, folder) }
    else
      window = UI::WebDialog.new(options)
      # The value is URI-encoded, because Internet Explorer can encode `skp:`
      # URLs in part.
      callbacks.each { |name, callback|
        window.add_action_callback(name) { |_dialog, encoded|
          callback.call(URI.decode_www_form_component(encoded))
        }
      }
      window.set_on_close { self.results_closed(window, folder) }
    end
    window.set_file(page)
    window.show
    # Keeps the window from being garbage collected while it is open.
    @windows << window
  end
  # rubocop:enable SketchupSuggestions/Compatibility

  # @param [UI::HtmlDialog, UI::WebDialog] window
  # @param [String] folder
  def self.results_closed(window, folder)
    @windows.delete(window)
    FileUtils.rm_rf(folder)
  end

  # Returns the page HtmlDialog shows. Each report is loaded once, in a frame of
  # its own, so that switching between them keeps their scroll position and
  # the call stack's expanded nodes.
  #
  # @param [Array<Hash>] reports
  # @param [Float] total_time
  # @return [String]
  def self.selector_html(reports, total_time)
    selected = self.results_report
    selected = reports.first[:id] unless reports.any? { |report| report[:id] == selected }
    buttons = reports.map { |report|
      id = CGI.escapeHTML(report[:id])
      label = CGI.escapeHTML(report[:label])
      %(<button role="tab" data-report="#{id}" data-label="#{label}" ) +
        %(aria-selected="#{report[:id] == selected}">#{label}</button>)
    }.join("\n")
    frames = reports.map { |report|
      id = CGI.escapeHTML(report[:id])
      css_class = report[:id] == selected ? ' class="selected"' : ''
      %(<iframe data-report="#{id}"#{css_class} src="#{CGI.escapeHTML(report[:path])}"></iframe>)
    }.join("\n")
    info = format('Total %.1f ms', total_time * 1000)
    <<-HTML
    <!DOCTYPE html>
    <html>
    <head>
    <meta charset="utf-8">
    <title>Profiling Results</title>
    <style>
      html, body { height: 100%; margin: 0; }
      body {
        display: flex;
        flex-direction: column;
        font: 13px -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
        color: #333;
        background: #f5f5f5;
      }
      nav {
        display: flex;
        align-items: center;
        padding: 8px 12px;
        background: #fff;
        border-bottom: 1px solid #e0e0e0;
      }
      nav button {
        font: inherit;
        margin-right: 4px;
        padding: 6px 14px;
        border: 0;
        border-radius: 6px;
        background: transparent;
        color: #555;
        cursor: pointer;
      }
      /* A hidden bold copy of the label makes each tab as wide as when it is
         selected, so that selecting a tab doesn't move the others. */
      nav button::after {
        content: attr(data-label);
        display: block;
        font-weight: 600;
        height: 0;
        overflow: hidden;
        visibility: hidden;
      }
      nav button:hover { background: #f0f0f0; }
      nav button[aria-selected="true"] { background: #e6ebf7; color: #1a3a8f; font-weight: 600; }
      nav .info { margin-left: auto; font-size: 12px; color: #888; }
      main { flex: 1; position: relative; }
      /* Hidden frames keep their size, so that a report that measures itself
         while hidden, such as the flame graph, is laid out correctly. */
      iframe {
        position: absolute;
        top: 0;
        left: 0;
        width: 100%;
        height: 100%;
        border: 0;
        visibility: hidden;
      }
      iframe.selected { visibility: visible; }
    </style>
    </head>
    <body>
    <nav role="tablist">
    #{buttons}
    <span class="info">#{info}</span>
    </nav>
    <main>
    #{frames}
    </main>
    <script>
      function select(id) {
        for (const button of document.querySelectorAll('nav button')) {
          button.setAttribute('aria-selected', button.dataset.report === id);
        }
        for (const frame of document.querySelectorAll('iframe')) {
          frame.classList.toggle('selected', frame.dataset.report === id);
        }
        sketchup.select_report(id);
      }

      for (const button of document.querySelectorAll('nav button')) {
        button.addEventListener('click', () => select(button.dataset.report));
      }

      // The reports link source files with `file://` URLs. A click on one is
      // sent to Ruby, which opens the file in the user's editor. Each link
      // gets its own handler, because the call stack report stops clicks on
      // its nodes from reaching the document.
      function hookFileLinks(frame) {
        for (const link of frame.contentDocument.querySelectorAll('a[href^="file:"]')) {
          link.addEventListener('click', (event) => {
            event.preventDefault();
            sketchup.open_file(link.getAttribute('href'));
          });
        }
      }

      for (const frame of document.querySelectorAll('iframe')) {
        if (frame.contentDocument && frame.contentDocument.readyState === 'complete') {
          hookFileLinks(frame);
        }
        frame.addEventListener('load', () => hookFileLinks(frame));
      }
    </script>
    </body>
    </html>
    HTML
  end

  # Returns the page WebDialog shows: the graph and the call stack side by
  # side.
  #
  # @param [String] graph_report
  # @param [String] callstack_report
  # @return [String]
  def self.frameset_html(graph_report, callstack_report)
    split = self.results_split
    # The reports link source files with `file://` URLs. A click on one is
    # sent to Ruby, which opens the file in the user's editor. HtmlDialog
    # provides the `sketchup` object, and WebDialog takes `skp:` URLs.
    <<-HTML
    <!DOCTYPE html>
    <html>
    <head>
      <meta http-equiv="X-UA-Compatible" content="IE=edge"/>
      <meta charset="utf-8">
      <script>
      function callRuby(name, value) {
        if (window.sketchup) {
          sketchup[name](value);
        } else {
          window.location = 'skp:' + name + '@' + encodeURIComponent(value);
        }
      }

      function onFileLinkClick() {
        callRuby('open_file', this.getAttribute('href'));
        return false;
      }

      function frameWidth(name) {
        // Internet Explorer has no `innerWidth`, and in quirks mode it reports
        // the width on `body` only.
        var frame = window.frames[name];
        return frame.innerWidth ||
          frame.document.documentElement.clientWidth ||
          frame.document.body.clientWidth;
      }

      // The split is measured between the two frames, without the border
      // between them, so that it doesn't drift each time it is saved. It is
      // saved once the user has stopped dragging the border.
      var saveSplitTimer = null;
      function onFrameResize() {
        clearTimeout(saveSplitTimer);
        saveSplitTimer = setTimeout(function () {
          var graph = frameWidth('graph');
          var callstack = frameWidth('callstack');
          if (graph + callstack > 0) {
            callRuby('save_split', 100 * graph / (graph + callstack));
          }
        }, 500);
      }

      // Each source link gets its own handler, because the call stack report
      // stops clicks on its nodes from reaching the document. Assigning
      // `onclick` and `onresize` also works in the Internet Explorer versions
      // that WebDialog uses.
      function hookFrames() {
        window.frames['graph'].onresize = onFrameResize;
        var names = ['graph', 'callstack'];
        for (var i = 0; i < names.length; i++) {
          var links = window.frames[names[i]].document.getElementsByTagName('a');
          for (var j = 0; j < links.length; j++) {
            var href = links[j].getAttribute('href') || '';
            if (href.indexOf('file:') === 0) {
              links[j].onclick = onFileLinkClick;
            }
          }
        }
      }
      </script>
    </head>
    <frameset cols="#{split}%, *" onload="hookFrames()">
      <frame src="#{graph_report}" name="graph" id="graph">
      <frame src="#{callstack_report}" name="callstack" id="callstack">
    </frameset>
    </html>
    HTML
  end

end # module
