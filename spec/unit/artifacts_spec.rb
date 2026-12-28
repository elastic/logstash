# Licensed to Elasticsearch B.V. under one or more contributor
# license agreements. See the NOTICE file distributed with
# this work for additional information regarding copyright
# ownership. Elasticsearch B.V. licenses this file to you under
# the Apache License, Version 2.0 (the "License"); you may
# not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#  http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.

require "spec_helper"
require "bundler"
require "rake"
require "tmpdir"
require_relative "../../lib/bootstrap/environment"
require "pluginmanager/main"
require_relative "../../lib/bootstrap/bundler"
require_relative "../../rakelib/default_plugins"

describe "artifact:prepare" do
  around do |example|
    Rake.with_application do
      Dir.mktmpdir do |dir|
        @root = Pathname.new(dir)
        example.run
      end
    end
  end

  let(:release) { @root.join("Gemfile.jruby-#{LogStash::Environment.ruby_abi_version}.lock.release") }
  let(:gemfile) { @root.join("Gemfile") }
  let(:template) { @root.join("Gemfile.template") }
  let(:installed) { "    example (2.0)\n" }
  let(:generated) { @root.join("Gemfile.lock") }
  let(:defaults) { %w[logstash-codec-avro logstash-codec-plain logstash-filter-date] }

  before do
    template.write(%(gem "example", "~> 2.0"\n))
    gemfile.write(template.read)
    stub_const("LogStash::Environment::GEMFILE", gemfile)
    stub_const("LogStash::RakeLib::DEFAULT_PLUGINS", defaults)
    stub_const("LogStash::Environment::RELEASE_LOCKFILE", release)
    stub_const("LogStash::Environment::LOCKFILE", generated)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("SKIP_PREPARE").and_return(nil)

    load File.expand_path("../../rakelib/artifacts.rake", __dir__), true
    Rake::Task.define_task("bootstrap")
    Rake::Task.define_task("plugin:install-default") { generated.write(installed) }
    Rake::Task["artifact:clean-bundle-config"].clear
  end

  it "allows default installation to create a missing Gemfile on a clean build" do
    release.write(installed)
    gemfile.delete
    Rake::Task["plugin:install-default"].enhance { gemfile.write(template.read) }
    Rake::Task["artifact:prepare"].invoke
    expect(gemfile.read).to eq(template.read)
    expect(generated.read).to eq(installed)
  end

  it "rejects a release lockfile changed by default plugin installation" do
    release.write("    example (1.0)\n")
    generated.write(release.read)
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(
      RuntimeError, /#{Regexp.escape(release.basename.to_s)} differs from Gemfile\.lock/
    )
    expect(release.read).to eq("    example (1.0)\n")
  end

  def install_plugins_preserving_requirements(plugins)
    installer = LogStash::PluginManager::Install.new("install")
    installer.preserve = true
    allow(LogStash::Bundler).to receive(:invoke!) { String.new }
    allow(LogStash::Bundler).to receive(:genericize_platform)
    gemfile.open("r+") do |io|
      allow(installer).to receive(:gemfile).and_return(LogStash::Gemfile.new(io).load)
      installer.send(:install_gems_list!, plugins.map { |name| name.is_a?(Array) ? name : [name, nil] })
    end
  end

  it "stops before installation when an earlier generated Gemfile masks a template change" do
    release.write(installed)
    install_plugins_preserving_requirements(defaults)
    original = gemfile.read
    template.write(%(gem "example", "~> 3.0"\n))
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /Gemfile differs/)
    expect(gemfile.read).to eq(original)
    expect(generated).not_to exist
  end

  it "accepts a previous default installation with the current template" do
    release.write(installed)
    install_plugins_preserving_requirements(defaults)
    Rake::Task["artifact:prepare"].invoke
    expect(generated.read).to eq(release.read)
  end

  it "allows packaging immediately after installing development gems" do
    release.write("DEPENDENCIES\n  example\n  logstash-codec-avro\n  logstash-codec-plain\n  logstash-filter-date\n")
    core = %w[logstash-codec-plain logstash-filter-date]
    stub_const("LogStash::RakeLib::CORE_SPECS_PLUGINS", core)
    require_relative "../../lib/bootstrap/artifact_inputs"
    LogStash::ArtifactInputs.track_install do
      install_plugins_preserving_requirements([["example", "~> 3.0"], ["dev-only", ">= 1"]])
      install_plugins_preserving_requirements(core)
    end
    LogStash::ArtifactInputs.track_install { install_plugins_preserving_requirements(defaults) }
    development = gemfile.read
    Rake::Task["plugin:install-default"].clear
    Rake::Task["plugin:install-default"].enhance do
      install_plugins_preserving_requirements(defaults)
      expect(gemfile.read).not_to include("dev-only")
      expect(gemfile.read).not_to include("~> 3.0")
      generated.write("DEPENDENCIES\n" + gemfile.read.scan(/^gem ["']([^"']+)/).flatten.sort.map { |name| "  #{name}\n" }.join)
    end
    Rake::Task["artifact:prepare"].invoke
    expect(gemfile.read).to eq(development)
    expect(@root.join("build/Gemfile.lock").read).to eq(release.read)
    expect(@root.join("build/Gemfile").read).not_to include("dev-only")
  end

  it "invalidates a tracked install after a default plugin is removed" do
    release.write(installed)
    require_relative "../../lib/bootstrap/artifact_inputs"
    LogStash::ArtifactInputs.track_install { install_plugins_preserving_requirements(defaults) }
    defaults.shift
    expect { LogStash::ArtifactInputs.check! }.to raise_error(RuntimeError, /Gemfile differs/)
  end

  it "rejects a changed template after a development install" do
    require_relative "../../lib/bootstrap/artifact_inputs"
    release.write(installed)
    LogStash::ArtifactInputs.track_install do
      install_plugins_preserving_requirements([["example", "~> 3.0"]])
      install_plugins_preserving_requirements(%w[logstash-codec-plain])
    end
    template.write(%(gem "example", "~> 4.0"\n))
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /Gemfile differs/)
  end

  it "accepts core spec plugins installed before the remaining defaults" do
    release.write(installed)
    install_plugins_preserving_requirements(%w[logstash-codec-plain logstash-filter-date])
    install_plugins_preserving_requirements(defaults)
    expect(LogStash::DSL.parse(gemfile.read).gems.map(&:name)).to eq(
      %w[example logstash-codec-plain logstash-filter-date logstash-codec-avro]
    )
    Rake::Task["artifact:prepare"].invoke
    expect(generated.read).to eq(release.read)
  end

  it "leaves custom Gemfile code untouched even when it declares the same gems" do
    release.write(installed)
    install_plugins_preserving_requirements(defaults)
    original = gemfile.read + "raise 'custom Gemfile evaluated'\n"
    gemfile.write(original)
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /Gemfile differs/)
    expect(gemfile.read).to eq(original)
    expect(generated).not_to exist
  end

  it "rejects a local path override for a default plugin before installation" do
    release.write(installed)
    install_plugins_preserving_requirements(defaults)
    original = gemfile.read.sub('gem "logstash-codec-plain"', 'gem "logstash-codec-plain", :path => "../plain"')
    gemfile.write(original)
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /Gemfile differs/)
    expect(gemfile.read).to eq(original)
    expect(generated).not_to exist
  end

  context "with a lockfile produced by bump_plugin_versions.rb" do
    let(:installed) do
      "GEM\n  specs:\n    logstash-input-example (2.0)\n\nDEPENDENCIES\n  logstash-input-example (>= 1.0)\n"
    end

    it "allows an omitted plugin requirement and missing final newline" do
      release.write(installed.delete_suffix(" (>= 1.0)\n"))
      Rake::Task["artifact:prepare"].invoke
      expect(generated.read).to eq(installed)
    end

    it "still rejects a changed resolved plugin version" do
      release.write(installed.delete_suffix(" (>= 1.0)\n").sub("(2.0)", "(1.0)"))
      expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /installDefaultGems/)
    end

    it "rejects changes to an explicit release requirement" do
      release.write(installed.sub(">= 1.0", ">= 1.5"))
      expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /installDefaultGems/)
    end
  end

  it "rejects a release lockfile left behind by a Ruby ABI change" do
    @root.join("Gemfile.jruby-0.0.lock.release").write(installed)
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /different Ruby ABI/)
    expect(generated).not_to exist
  end

  it "allows branches without a release lockfile" do
    gemfile.write(%(gem "custom"\n))
    Rake::Task["artifact:prepare"].invoke
    expect(generated).to exist
  end

  it "fails if installation leaves no lockfile to compare with the release" do
    release.write("    example (1.0)\n")
    Rake::Task["plugin:install-default"].clear
    expect { Rake::Task["artifact:prepare"].invoke }.to raise_error(RuntimeError, /installDefaultGems/)
  end
end
