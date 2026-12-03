require 'rbconfig'

module SpeedUp

  # Sorts profiled methods into the SketchUp API, Ruby, and the top-level
  # modules of extensions.
  class MethodGroups

    # Top-level modules of the SketchUp API.
    API_NAMESPACES = %w[
      Geom Layout LanguageHandler Length Sketchup SketchupExtension UI
    ].freeze

    def initialize
      @ruby_dirs = [RbConfig::CONFIG['rubylibdir'], *Gem.path].compact.map { |dir| normalize(dir) }
      # This finds SketchUp's own Ruby files, not SpeedUp's.
      @sketchup_dir = normalize(Sketchup.find_support_file('Tools')) # rubocop:disable SketchupSuggestions/SketchupFindSupportFile
    end

    # @param [RubyProf::MethodInfo] method_info
    # @return [Symbol, String] `:sketchup`, `:ruby`, the name of an extension's
    #   top-level module, or `:global` for the block given to SpeedUp.profile.
    def group_of(method_info)
      return :global if method_info.klass_name == '[global]'

      root = root_namespace(method_info.klass_name)
      source_file = method_info.source_file.to_s
      if source_file.empty? || source_file.start_with?('<internal:')
        return API_NAMESPACES.include?(root) ? :sketchup : :ruby
      end

      path = normalize(source_file)
      return :ruby if @ruby_dirs.any? { |dir| path.start_with?(dir) }
      return :sketchup if @sketchup_dir && path.start_with?(@sketchup_dir)

      root
    end

    private

    # Returns the top-level module of a class name as ruby-prof writes it, such
    # as `Sketchup` for `<Class::Sketchup::Face>`.
    #
    # @param [String] klass_name
    # @return [String]
    def root_namespace(klass_name)
      klass_name.sub(/\A<\w+::(.+)>\z/, '\1').split('::').first.to_s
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
