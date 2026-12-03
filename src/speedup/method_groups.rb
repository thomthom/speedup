require 'rbconfig'

module SpeedUp

  # Sorts profiled methods into the SketchUp API, Ruby, and the extensions
  # registered with SketchUp.
  class MethodGroups

    # Top-level modules of the SketchUp API.
    API_NAMESPACES = %w[
      Geom Layout LanguageHandler Length Sketchup SketchupExtension UI
    ].freeze

    def initialize
      @ruby_dirs = [RbConfig::CONFIG['rubylibdir'], *Gem.path].compact.map { |dir| normalize(dir) }
      # This finds SketchUp's own Ruby files, not SpeedUp's.
      @tools_dir = normalize(Sketchup.find_support_file('Tools')) # rubocop:disable SketchupSuggestions/SketchupFindSupportFile
      @extension_dirs = {}
      @loaders = {}
      Sketchup.extensions.each { |extension|
        loader = extension.extension_path
        next if loader.nil? || loader.empty?

        # An extension's files are in a folder with the same name as its loader
        # file.
        dir = File.join(File.dirname(loader), File.basename(loader, '.*'))
        @extension_dirs[normalize(dir)] = extension.name
        @loaders[normalize(loader)] = extension.name
      }
      # Nested folders are matched before the folders they are in.
      @extension_dirs = @extension_dirs.sort_by { |dir, _name| -dir.size }
      @extension_names = @loaders.values.uniq
      @namespaces = {}
    end

    # @param [Symbol, String] group A group from {#group_of}.
    # @return [Boolean] Whether the group is an extension registered with
    #   SketchUp, not other code such as a profile test.
    def extension?(group)
      @extension_names.include?(group)
    end

    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String] `:sketchup`, `:ruby`, or the name of an
    #   extension. The block given to SpeedUp.profile is `:global`. Code
    #   outside any extension, such as a profile test, is grouped by its class
    #   or module.
    def group_of(method_info)
      return :global if method_info.klass_name == '[global]'

      namespace = class_name(method_info.klass_name)
      root = namespace.split('::').first.to_s
      path = method_info.source_file.to_s
      # Methods written in C have no file.
      if path.empty? || path.start_with?('<internal:')
        return :sketchup if API_NAMESPACES.include?(root)

        return extension_of_namespace(namespace) || :ruby
      end
      # From Ruby 3.3, code from `eval` names the file that ran it, as in
      # `(eval at C:/path/file.rb:12)`. Other code from `eval`, such as code
      # typed in the Ruby Console, has no file.
      path = path[/\A\(eval at (.+):\d+\)\z/, 1].to_s if path.start_with?('(')
      unless path.match?(%r{\A([a-z]:)?[/\\]}i)
        # SketchUp defines some API methods with `eval`, and names others
        # after its own C++ files, such as `runits.cpp` for `Length`.
        return API_NAMESPACES.include?(root) ? :sketchup : namespace
      end

      # A file outside the extensions isn't extension code, even when it
      # reopens an extension's class.
      extension_of_file(path) || library_of_file(path) || namespace
    end

    private

    # Returns the class a method is defined on, as written in Ruby. ruby-prof
    # writes a singleton class as `<Class::Foo>`, and the singleton class of
    # that as `<Class::<Class::Foo>>`.
    #
    # @param [String] klass_name
    # @return [String]
    def class_name(klass_name)
      name = klass_name
      loop {
        outer = name.sub(/\A<\w+::(.+)>\z/, '\1')
        return name if outer == name

        name = outer
      }
    end

    # @param [String] path
    # @return [String, nil]
    def extension_of_file(path)
      dir = normalize(path)
      return @loaders[dir] if @loaders.key?(dir)

      @extension_dirs.each { |extension_dir, name| return name if dir.start_with?(extension_dir) }
      nil
    end

    # Files directly in SketchUp's Tools folder are SketchUp's own. Its
    # subfolders hold extensions shipped with SketchUp, which are registered
    # like any other, and Ruby's standard library and gems.
    #
    # @param [String] path
    # @return [Symbol, nil]
    def library_of_file(path)
      dir = normalize(path)
      return :ruby if @ruby_dirs.any? { |ruby_dir| dir.start_with?(ruby_dir) }
      return nil unless @tools_dir && dir.start_with?(@tools_dir)

      normalize(File.dirname(path)) == @tools_dir ? :sketchup : :ruby
    end

    # Finds the extension that defines a class or module, from the innermost
    # of its enclosing namespaces whose definition Ruby can locate, which
    # includes a compiled library's file. This places classes written in C or
    # C++ with the extension that loads them.
    #
    # Several extensions can share a namespace, such as a developer's
    # top-level module, and Ruby records only the first file that defined it.
    # So the namespace is accepted only when that file, the files of its own
    # methods and the files that define its constants all belong to one
    # extension.
    #
    # Ruby 2.5 can't tell where a constant was defined, so in SketchUp 2019 and
    # 2020 such classes count as Ruby.
    #
    # @param [String] namespace
    # @return [String, nil]
    def extension_of_namespace(namespace)
      return nil unless Object.respond_to?(:const_source_location)

      @namespaces.fetch(namespace) {
        @namespaces[namespace] = find_extension_of_namespace(namespace)
      }
    end

    # @param [String] namespace
    # @return [String, nil]
    def find_extension_of_namespace(namespace)
      modules(namespace).reverse_each { |outer_module, name, inner_module|
        location = outer_module.const_source_location(name, false)
        next if location.nil? || location.empty?

        return sole_extension(inner_module, location)
      }
      nil
    end

    # Returns the modules a namespace is made of, from the outermost. It stops
    # at a name that isn't a constant's, such as `#<Class:0x…>`, at one that
    # isn't a module, such as an object kept in a constant, and at one set to
    # autoload, which would load code that the profiled code didn't.
    #
    # @param [String] namespace
    # @return [Array<Array>] `[outer_module, name, module]` for each.
    def modules(namespace)
      outer_module = Object
      namespace.split('::').each_with_object([]) { |name, modules|
        break modules unless name.match?(/\A[A-Z]\w*\z/)
        break modules unless outer_module.const_defined?(name, false) && !outer_module.autoload?(name)

        inner_module = outer_module.const_get(name, false)
        break modules unless inner_module.is_a?(Module)

        modules << [outer_module, name, inner_module]
        outer_module = inner_module
      }
    end

    # @param [Module] namespace
    # @param [Array] location Where the namespace was first defined.
    # @return [String, nil] The one extension that the namespace's files
    #   belong to. Files outside any extension, such as a profile test, are
    #   left out.
    def sole_extension(namespace, location)
      names = namespace.instance_methods(false) + namespace.private_instance_methods(false)
      locations = names.map { |name| namespace.instance_method(name).source_location }
      # A class can define its own `method`, so the singleton class is asked.
      locations += namespace.singleton_methods(false).map { |name|
        namespace.singleton_class.instance_method(name).source_location
      }
      locations += namespace.constants(false).map { |name| namespace.const_source_location(name, false) }
      locations << location
      extensions = locations.compact.map { |file, _line| file && extension_of_file(file) }.compact.uniq
      extensions.size == 1 ? extensions.first : nil
    end

    # @param [String, nil] path
    # @return [String, nil]
    def normalize(path)
      return nil if path.nil?

      path = File.expand_path(path)
      path = path.downcase if Sketchup.platform == :platform_win
      path.end_with?('/') ? path : "#{path}/"
    end

  end # class

end # module
