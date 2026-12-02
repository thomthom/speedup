require 'fileutils'

require 'sketchup.rb'


module SpeedUp

  POINTER_SIZE = ['a'].pack('P').size * 8

  # Returns the folder that holds the pre-built ruby-prof for the running
  # SketchUp.
  #
  # @return [String]
  def self.vendored_gems_path
    precompiled_path = File.join(__dir__, 'precompiled-gems')
    ruby_version = RUBY_VERSION.split('.')[0, 2].join
    ruby_path = File.join(precompiled_path, "Ruby#{ruby_version}")
    platform = Sketchup.platform == :platform_win ? 'win' : 'mac'
    gems_folder_name = if Sketchup.platform == :platform_win
      "Gems#{POINTER_SIZE}"
    else
      "Gems"
    end
    File.join(ruby_path, platform, gems_folder_name)
  end

  # Returns the versions of ruby-prof that SpeedUp ships for the running
  # SketchUp. Usually there is one.
  #
  # @return [Array<Gem::Version>]
  def self.vendored_ruby_prof_versions
    pattern = File.join(self.vendored_gems_path, 'specifications', 'ruby-prof-*.gemspec')
    Dir.glob(pattern).map { |path|
      spec = Gem::Specification.load(path)
      puts "Warning: SpeedUp was unable to read #{path}." if spec.nil?
      spec && spec.version
    }.compact
  end

  # Returns the version of ruby-prof that SpeedUp loads in the running
  # SketchUp. If a newer version was vendored without removing the older one,
  # Setup installs both, and SpeedUp loads the newest.
  #
  # @return [String, nil] `nil` when SpeedUp ships no ruby-prof for it.
  def self.vendored_ruby_prof_version
    versions = self.vendored_ruby_prof_versions
    versions.empty? ? nil : versions.max.to_s
  end

  # Activates the ruby-prof version that SpeedUp ships for the running
  # SketchUp, so that an older version installed by an earlier SpeedUp isn't
  # loaded instead. Where SpeedUp ships none, any installed version is used.
  #
  # The specification is activated directly, as `require` does, because `gem`
  # skips gems built for another platform. SketchUp's platform is
  # `x64-mswin64-140`, while the pre-built gem for Ruby 2.7 is `x64-mingw32`.
  # Only the copy in SketchUp's own gems folder is used, where Setup installs
  # it. SketchUp also searches `Gem.user_dir`, which can hold a copy built for
  # a standalone Ruby. RubyGems lists a version that is installed in several
  # folders only once, from the first folder it searches, which is
  # `Gem.user_dir`. So the specification is read from SketchUp's gems folder
  # rather than looked up through RubyGems.
  #
  # @raise [Gem::LoadError] when that version isn't installed.
  def self.activate_ruby_prof
    version = self.vendored_ruby_prof_version
    return gem('ruby-prof') if version.nil?

    required = Gem::Version.new(version)
    pattern = File.join(Gem.dir, 'specifications', 'ruby-prof-*.gemspec')
    specs = Dir.glob(pattern).map { |path| Gem::Specification.load(path) }.compact
    spec = specs.find { |s| s.version == required }
    raise Gem::LoadError, "ruby-prof #{version} is not installed in #{Gem.dir}" if spec.nil?

    spec.activate
  end

  # Removes the ruby-prof versions in SketchUp's gems folder that SpeedUp no
  # longer ships, such as those an earlier SpeedUp installed. Left in place,
  # RubyGems warns about those that lack an extensions folder every time it
  # looks through the gems folder.
  #
  # @param [Array<Gem::Version>] keep
  def self.remove_other_ruby_prof_versions(keep)
    Dir.glob(File.join(Gem.dir, 'specifications', 'ruby-prof-*.gemspec')) { |spec_path|
      spec = Gem::Specification.load(spec_path)
      next if spec.nil? || keep.include?(spec.version)

      puts "> Removing #{spec.full_name}..."
      FileUtils.rm_r(spec.gem_dir) if File.directory?(spec.gem_dir)
      Dir.glob(File.join(Gem.dir, 'extensions', '*', '*', spec.full_name)) { |path|
        FileUtils.rm_r(path)
      }
      File.delete(spec_path)
    }
  end

  def self.setup
    SKETCHUP_CONSOLE.show

    puts 'Setting up SpeedUp...'

    puts 'Installing pre-compiled rubo-prof...'

    puts '> Checking for compatible version...'
    gems_source = self.vendored_gems_path
    puts "> Source: #{gems_source} (Exists: #{File.exist?(gems_source)})"
    versions = self.vendored_ruby_prof_versions
    if versions.empty?
      puts "SpeedUp doesn't include ruby-prof for Ruby #{RUBY_VERSION} on this platform."
      return false
    end

    destination = Gem.dir
    puts "> Target: #{destination} (Exists: #{File.exist?(destination)})"

    # A loaded ruby-prof binary can't be deleted until SketchUp restarts.
    self.remove_other_ruby_prof_versions(versions) unless defined?(RubyProf)

    puts '> Installing...'
    Sketchup::Console.send(:public, :puts)
    FileUtils.copy_entry(gems_source, destination, preserve = false)

    begin
      puts '> Loading...'
      # RubyGems caches the gem specifications it has found, so it has to look
      # again to find the one that was just copied.
      Gem.clear_paths
      self.activate_ruby_prof
      require 'ruby-prof'
      require 'speedup/runner'
    rescue LoadError => error
      puts "SpeedUp installed ruby-prof #{versions.max}, but was unable to load it:"
      puts error.message
    ensure
      puts 'Done!'
    end

    self.setup?
  end


  def self.setup?
    !defined?(RubyProf).nil?
  end

end # module
