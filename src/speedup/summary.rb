require 'speedup/method_groups'

module SpeedUp

  # The figures of a profile run that the Summary report shows: which
  # extensions the time went to, the hot path through the call tree, and the
  # SketchUp API calls that took the most time. Times are in seconds.
  #
  # Ruby code runs several times slower under the profiler than SketchUp API
  # calls, whose times are close to what they are without it.
  class Summary

    MAX_HOT_CALLS = 6
    MAX_API_CALLS = 10

    # Whether ruby-prof recorded the call tree that the summary needs, which it
    # does from 1.0.
    #
    # @param [RubyProf::Profile] result
    def self.supported?(result)
      thread = result.threads.first
      method = thread && thread.methods.first
      method.nil? || method.respond_to?(:call_trees)
    end

    # @return [String] What was measured, such as `Wall Time`.
    attr_reader :measure_mode

    # @return [Float] The time of every thread.
    attr_reader :total

    # @return [Array<Hash>] Each extension's `:name` and `:time`, the largest
    #   first, and the time of code outside any extension last, with no name.
    attr_reader :extensions

    # The hot path follows the call that took the most time down the call
    # tree, as long as it took more than half of the time of the method that
    # made it. It ends at the hot spot, a method that spends most of the time
    # itself, or that splits it among several calls. The calls the hot spot
    # made follow it, the slowest first.
    #
    # @return [Array<Hash>] Each method's `:method` name, `:file` and `:line`
    #   of the call, `:time`, `:self_time` and number of `:calls`, `:depth` in
    #   the path, and whether it is the `:hot` spot. The block given to
    #   `SpeedUp.profile` has no method name.
    attr_reader :hot_path

    # @return [Array<Hash>] The slowest API calls: each one's `:method` name,
    #   `:time`, number of `:calls`, whether it `:ran_block`, and the `:file`,
    #   `:line`, `:caller` and `:caller_extension` it was called from. A call
    #   from the block given to `SpeedUp.profile` has no caller.
    attr_reader :api_calls

    # @param [RubyProf::Profile] result
    def initialize(result)
      @groups = MethodGroups.new
      @group_cache = {}
      @measure_mode = result.respond_to?(:measure_mode_name) ? result.measure_mode_name : 'Wall Time'
      collect(result)
      @extensions = extension_rows
      @hot_path = hot_path_rows(result)
      @api_calls = api_call_rows
    end

    # @return [Hash]
    def to_h
      {
        measure_mode: @measure_mode,
        total: @total,
        extensions: @extensions,
        hot_path: @hot_path,
        api_calls: @api_calls,
      }
    end

    private

    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String]
    def group_of(method_info)
      @group_cache.fetch(method_info.full_name) {
        @group_cache[method_info.full_name] = @groups.group_of(method_info)
      }
    end

    # Returns a method's name as it is written in Ruby, such as `Foo.bar` for
    # ruby-prof's `<Module::Foo>#bar`.
    #
    # @param [String] full_name
    # @return [String]
    def method_name(full_name)
      full_name.sub(/\A<\w+::(.+)>#/, '\1.')
    end

    # @param [RubyProf::Profile] result
    def collect(result)
      @total = 0.0
      @extension_times = Hash.new(0.0)
      @api_call_times = Hash.new { |hash, key| hash[key] = { time: 0.0, called: 0, block: false } }
      result.threads.each { |thread|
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
        @extension_times[extension || :other] += call_tree.self_time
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

      api_call = @api_call_times[[method_info.full_name, file, line, caller_info.full_name]]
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

    # @return [Array<Hash>]
    def extension_rows
      names = (@extension_times.keys - [:other]).sort_by { |name| -@extension_times[name] }
      rows = names.map { |name| { name: name, time: @extension_times[name] } }
      rows << { name: nil, time: @extension_times[:other] } if @extension_times.key?(:other)
      rows
    end

    # @param [RubyProf::Profile] result
    # @return [Array<Hash>]
    def hot_path_rows(result)
      path, calls = hot_path_calls(result)
      rows = path.each_with_index.map { |(call, self_time), depth|
        hot_path_row(call, self_time, depth, hot: depth == path.size - 1)
      }
      calls.sort_by { |call| -total_time(call) }.first(MAX_HOT_CALLS).each { |call|
        _calls, self_time = calls_made(call)
        rows << hot_path_row(call, self_time, path.size)
      }
      rows
    end

    # The line is that of the call tree that took the most time.
    #
    # @param [Array<RubyProf::CallTree>] call
    # @param [Float] self_time
    # @param [Integer] depth
    # @param [Boolean] hot Whether the hot path ends here.
    # @return [Hash]
    def hot_path_row(call, self_time, depth, hot: false)
      target = call.first.target
      _caller_info, file, line = call_site(call.max_by(&:total_time))
      {
        method: group_of(target) == :global ? nil : method_name(target.full_name),
        file: file,
        line: line,
        time: total_time(call),
        self_time: self_time,
        calls: call.sum(&:called),
        depth: depth,
        hot: hot,
      }
    end

    # A call is the call trees of the calls one method made to another, which
    # ruby-prof records apart when they were made from different blocks.
    #
    # @param [RubyProf::Profile] result
    # @return [Array] Each call on the hot path, from the top, with its
    #   method's own time, and the calls made by the last of them.
    def hot_path_calls(result)
      thread = result.threads.max_by { |profiled_thread| profiled_thread.call_tree.total_time }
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

    # @return [Array<Hash>]
    def api_call_rows
      slowest = @api_call_times.sort_by { |_key, call| -call[:time] }.first(MAX_API_CALLS)
      slowest.map { |(name, file, line, caller_name), call|
        caller_group = @group_cache[caller_name]
        {
          method: method_name(name),
          time: call[:time],
          calls: call[:called],
          ran_block: call[:block],
          file: file,
          line: line,
          caller: caller_group == :global ? nil : method_name(caller_name),
          caller_extension: @groups.extension?(caller_group) ? caller_group : nil,
        }
      }
    end

  end # class

end # module
