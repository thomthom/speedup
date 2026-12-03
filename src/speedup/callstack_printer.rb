if defined?(RubyProf)

  module SpeedUp

    # Before 1.0, ruby-prof wrote the call stack report's header in code. SpeedUp
    # replaced it so that WebDialog's Internet Explorer renders the report in its
    # newest mode, and to use a sans-serif font. Newer versions write the report
    # from a template, and don't call these methods.
    if RubyProf::VERSION.to_i < 1

      class CallStackPrinter < RubyProf::CallStackPrinter

        def print_header
          @output.puts '<html><head>'
          @output.puts '<meta http-equiv="X-UA-Compatible" content="IE=edge"/>'
          @output.puts '<meta http-equiv="content-type" content="text/html; charset=utf-8">'
          @output.puts "<title>#{h title}</title>"
          print_css
          print_java_script
          @output.puts '</head><body><div style="display: inline-block;">'
          print_title_bar
          print_commands
          print_help
        end

        def print_css
          super
          @output.puts <<-END_CSS
            <style type="text/css">
            body {
              font-family: sans-serif;
            }
            </style>
          END_CSS
        end

      end # class

    else

      CallStackPrinter = RubyProf::CallStackPrinter

    end

  end # module

end
