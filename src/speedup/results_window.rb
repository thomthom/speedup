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

  # Shows the graph report and the call stack report side by side.
  #
  # @param [String] graph_report
  # @param [String] callstack_report
  def self.show_results(graph_report, callstack_report)
    report = File.join(Sketchup.temp_dir, 'profup-report.html')
    File.write(report, self.results_html(graph_report, callstack_report))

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
    # key. The split between the reports is saved by SpeedUp.
    callbacks = {
      'open_file' => ->(href) { self.open_in_editor(href) },
      'save_split' => ->(percent) { self.results_split = percent.to_f },
    }
    @windows ||= Set.new
    if defined?(UI::HtmlDialog)
      window = UI::HtmlDialog.new(options)
      callbacks.each { |name, callback|
        window.add_action_callback(name) { |_context, value| callback.call(value) }
      }
      window.set_on_closed { @windows.delete(window) }
    else
      window = UI::WebDialog.new(options)
      # The value is URI-encoded, because Internet Explorer can encode `skp:`
      # URLs in part.
      callbacks.each { |name, callback|
        window.add_action_callback(name) { |_dialog, encoded|
          callback.call(URI.decode_www_form_component(encoded))
        }
      }
      window.set_on_close { @windows.delete(window) }
    end
    window.set_file(report)
    window.show
    # Keeps the window from being garbage collected while it is open.
    @windows << window
  end

  # @param [String] graph_report
  # @param [String] callstack_report
  # @return [String]
  def self.results_html(graph_report, callstack_report)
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
