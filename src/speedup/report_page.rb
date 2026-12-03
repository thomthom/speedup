require 'cgi'

module SpeedUp

  # The page layout and helpers of SpeedUp's own reports, which are styled to
  # match ruby-prof 2.0's.
  module ReportPage

    STYLE = <<-CSS.freeze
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
      td.empty { color: #888; text-align: center; padding: 1.5rem; }
      a.source { color: #0D2483; font-family: Consolas, Menlo, monospace; font-size: 12px; }
      .muted { font-style: normal; color: #888; }
    CSS

    private

    # @param [Object] text
    # @return [String]
    def h(text)
      CGI.escapeHTML(text.to_s)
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

    # Returns a method's name as it is written in Ruby, such as `Foo.bar` for
    # ruby-prof's `<Module::Foo>#bar`.
    #
    # @param [String] full_name
    # @return [String]
    def method_name(full_name)
      full_name.sub(/\A<\w+::(.+)>#/, '\1.')
    end

    # The results window opens these links in the user's editor.
    #
    # @param [String, nil] file
    # @param [Integer] line
    # @return [String]
    def source_link(file, line)
      file ||= '(unknown)'
      location = "#{File.basename(file)}:#{line}"
      if File.file?(file)
        %(<a class="source" href="file://#{h(file)}##{line}" title="#{h(file)}:#{line}">#{h(location)}</a>)
      else
        %(<span class="muted" title="#{h(file)}:#{line}">#{h(location)}</span>)
      end
    end

    # @param [RubyProf::Profile] result
    # @return [String]
    def measure_mode(result)
      result.respond_to?(:measure_mode_name) ? result.measure_mode_name : 'Wall Time'
    end

    # @param [String] title
    # @param [String] heading
    # @param [String] body
    # @param [String] style
    # @param [String] script
    # @return [String]
    def page(title, heading, body, style: '', script: '')
      <<-HTML
      <!DOCTYPE html>
      <html>
      <head>
      <meta charset="utf-8">
      <title>#{h(title)}</title>
      <style>
      #{STYLE}
      #{style}
      </style>
      </head>
      <body>
      <header>
        <h6>#{h(title)}</h6>
        <h1>#{h(heading)}</h1>
      </header>
      <main>
      #{body}
      </main>
      <script>
      #{script}
      </script>
      </body>
      </html>
      HTML
    end

  end # module

end # module
