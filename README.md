# RubyProf wrapper for SketchUp

**NOTE: This is work in process. Early stages and things will change.**

This is a profiling tool for SketchUp Ruby extensions. It wraps [`Benchmark`](https://ruby-doc.org/stdlib-2.2.4/libdoc/benchmark/rdoc/Benchmark.html) and the [`RubyProf`](https://github.com/ruby-prof/ruby-prof) gem.

![Profiling in SketchUp](docs/images/profiling.png)

## Setup

[RubyProf](https://github.com/ruby-prof/ruby-prof) is a gem that needs to be compiled as it's installed. This prevents it from being installed from within SketchUp under Windows. To compile gems you need the [Ruby DevKit](https://rubyinstaller.org/add-ons/devkit.html) to be configured for the compiler.

Additionally the gem started misbehaving in SketchUp 2017 and up. The profiler isn't able to display the results correctly, thinking there are more threads running. A workaround has been to hack the gem into being single threaded: https://github.com/thomthom/ruby-prof/

To make it easier for SketchUp extension developers this extension bundles pre-compiled versions of RubyProf and will attempt to install it into SketchUp's gems directory.

`Extensions > Developer > SpeedUp > Setup` (From SketchUp 2021.1)

`Extensions > SpeedUp > Setup`  (Before SketchUp 2021.1)

After an update, SpeedUp may ship a newer ruby-prof than the one installed. The Ruby Console then says that SpeedUp was unable to load it, and Setup installs it.

### Compatibility / Version Chart

| SketchUp | Ruby | ruby-prof (Win) | ruby-prof (Mac) |
| --- | --- | --- | --- |
| SU2027.0+ | 3.4.9+ | 2.0.5 | n/a |
| SU2024.0+ | 3.2.2+ | 2.0.5 | 1.6.3 |
| SU2021.1+ | 2.7.2+ | 1.4.3 | 1.4.3 |
| SU2021.0 | 2.7.1 | [bugged](https://bugs.ruby-lang.org/issues/17152) | [bugged](https://bugs.ruby-lang.org/issues/17152) |
| SU2019.0+ | 2.5+ | 1.4.3 | 1.4.3 |
| SU2017.0+ | 2.2+ | 0.16.2 | 0.17.0 |
| SU2015.0+ (64bit) | 2.0+ | 0.16.2 | n/a |
| SU2014.0+ (32bit) | 2.0+ | 0.15.1 | n/a |

The varying ruby-prof versions for older versions vary due to challenges compiling older versions.

## Profiling results

A profile run opens a window with these reports:

| Report | Shows | Available |
| --- | --- | --- |
| Summary | The time spent in each extension, the hot path through your code, and the slowest SketchUp API calls. | ruby-prof 1.0+ (SU2019+) |
| Flame graph | The call stacks as stacked bars, each as wide as the time spent in it. | ruby-prof 2.0+ (SU2024+ on Windows) |
| Call stack | The call tree, with each call's share of the time. | All |
| Graph | Each method with its callers and the methods it calls. | All |

Before SketchUp 2017 the window shows the call stack and the graph side by side.

Links to source files in the reports open in your editor. Set the command that opens it with `SpeedUp > Editor Command...`. `{file}` and `{line}` in the command are replaced with the file and the line number. The default opens Visual Studio Code, with `code --goto "{file}:{line}"` on Windows. An empty command restores the default.

## Creating performance tests

### Profiling

Similar to how you create test units using `Minitest` (Or [TestUp](https://github.com/SketchUp/testup-2) tests), you create profile tests by inheriting from `SpeedUp::ProfileTest`.

**Example profile test case**

```ruby
require 'speedup.rb'

module Example
  # Put your profile tests in a namespace to allow SpeedUp to discover all
  # tests related to that namespace.
  module Profiling
    # The class name is what will be used as the group name for the tests.
    # PR_ShadowRender will display as "ShadowRender" in the menus
    # that `SpeedUp.build_menus` generates.
    class PR_ShadowRender < SpeedUp::ProfileTest

      def setup
        # Setup code here. This is run before every test.
      end

      def teardown
        # Teardown code here. This is run after every test.
      end

      # Any method starting will "profile_" will be treated as a profile
      # test.

      def profile_render_to_face_8x8x1
        # Code you want to profile here.
      end

      def profile_render_to_face_8x8x2
        # Code you want to profile here.
      end

      def profile_render_to_face_32x32x2
        # Code you want to profile here.
      end

    end # class
  end # module
end # module
```

```ruby
module Example
  menu = UI.menu('Plugins').add_submenu('Example')
  menu_profile = menu.add_submenu('Profile')
  # This line will scan the Example::Profiling module for
  # `SpeedUp::ProfileTest` derived classes and build menus for them.
  SpeedUp.build_menus(menu_profile, Example::Profiling)
end # module
```

Full example: https://github.com/thomthom/shadow-texture/blob/master/profiling/PR_ShadowRender.rb

![Profiling menus in SketchUp](docs/images/profiling-menu.png)

### Benchmarking

Profiling adds overhead to the code you run. If you want to get a notion of the actual time it takes you can run the profile tests with `Benchmark`.

![Benchmarking menus in SketchUp](docs/images/benchmarking-menu.png)

![Benchmarking in SketchUp](docs/images/benchmarking.png)

When the tests of a class compare alternatives, mark each test with `compare`, to say which group it belongs to and which variant it is. Tools that chart benchmarks, such as the SketchUp bridge in [sketchup-extension-vscode-project](https://github.com/thomthom/sketchup-extension-vscode-project), then draw the tests of a group side by side, with a color for each variant. `compare` applies to the test defined right after it. Loading the class raises an error when a `compare` isn't followed by a test, or when two tests have the same group and variant.

```ruby
class PR_SoftSelection < SpeedUp::ProfileTest

  compare group: '250 mm', variant: 'plain'
  def profile_radius_250
    @selection.radius = 250.mm
  end

  compare group: '250 mm', variant: 'connected'
  def profile_radius_250_connected
    @selection_connected.radius = 250.mm
  end

end # class
```

## Running from the console

For quick profiling that you don't want to save with the project and run again later, SpeedUp can be used from the Ruby Console.

```ruby
def fibonacci(number)
  return number if number == 0
  return number if number == 1

  fibonacci(number - 1) + fibonacci(number - 2)
end

SpeedUp.profile { fibonacci(20) }
```