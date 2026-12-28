require "digest"
require "fileutils"
require_relative "environment"

module LogStash::ArtifactInputs
  module_function

  def check!
    release = LogStash::Environment::RELEASE_LOCKFILE
    if release.exist?
      verify_default_gemfile!
    elsif release.dirname.glob("Gemfile.jruby-*.lock.release").any?
      raise "Found a release lockfile for a different Ruby ABI. Expected #{release.basename}."
    end
    release
  end

  # Track only installations that started from known inputs. Never evaluate
  # the local Gemfile to determine whether it is safe to package.
  def fingerprint
    file = LogStash::Environment::GEMFILE
    require_relative "../../rakelib/default_plugins"
    plugins = [LogStash::RakeLib::DEFAULT_PLUGINS, LogStash::RakeLib::CORE_SPECS_PLUGINS]
    Digest::SHA256.hexdigest(Marshal.dump(plugins)) + ":" +
      [file.dirname.join("Gemfile.template"), file, LogStash::Environment::RELEASE_LOCKFILE].
        map { |input| Digest::SHA256.file(input.to_s).hexdigest }.join(":")
  end

  # Install from the template while retaining the developer's inputs. Only
  # publish the two archive inputs after lockfile verification succeeds.
  def prepare_bundle
    gemfile = LogStash::Environment::GEMFILE
    lock = LogStash::Environment::LOCKFILE
    unless gemfile.file? && stamp.file? && stamp.read == fingerprint
      yield
      return false
    end

    saved = [gemfile, lock, stamp].map { |file| [file, file.file? ? file.binread : nil] }
    begin
      FileUtils.cp(gemfile.dirname.join("Gemfile.template"), gemfile)
      yield
      [gemfile, lock].each { |file| FileUtils.cp(file, stamp.dirname.join(file.basename)) }
      true
    ensure
      saved.each { |file, bytes| bytes ? file.binwrite(bytes) : FileUtils.rm_f(file) }
    end
  end

  def stamp
    LogStash::Environment::GEMFILE.dirname.join("build", "artifact-gemfile.sha256")
  end

  def track_install
    return yield unless LogStash::Environment::RELEASE_LOCKFILE.file?
    begin
      verify_default_gemfile!
    rescue RuntimeError
      return yield # Custom development environments remain usable but untracked.
    end
    result = yield
    FileUtils.mkdir_p(stamp.dirname)
    stamp.write(fingerprint) if LogStash::Environment::GEMFILE.file?
    result
  end

  # install-default preserves existing requirements. Accept both bootstrap's
  # template copy and Gemfiles written by the development or default installation.
  def verify_default_gemfile!
    require_relative "../pluginmanager/gemfile"
    gemfile = LogStash::Environment::GEMFILE
    template = gemfile.dirname.join("Gemfile.template")
    return unless gemfile.exist?
    return if FileUtils.compare_file(template, gemfile)

    return if stamp.file? && stamp.read == fingerprint

    require_relative "../../rakelib/default_plugins"
    actual = generated_gemfile_parts(gemfile.read)
    [LogStash::RakeLib::DEFAULT_PLUGINS, LogStash::RakeLib::CORE_SPECS_PLUGINS].each do |plugins|
      expected = template.open { |io| LogStash::Gemfile.new(io).load(false) }
      plugins.each { |plugin| expected.add(plugin) unless expected.find(plugin) }
      return if actual == generated_gemfile_parts(expected.generate)
    end

    raise "Gemfile differs from Gemfile.template and the default plugins. " \
          "Save local changes before running ./gradlew clean assembleTarDistribution."
  end

  # --preserve keeps core spec plugins in their original positions. The Gemset
  # writer emits one complete declaration per gem, including requirements and
  # options. Compare those in any order without evaluating arbitrary local Ruby.
  def generated_gemfile_parts(contents)
    declarations, preamble = contents.lines.partition { |line| line.start_with?("gem ") }
    [preamble, declarations.sort]
  end
end
