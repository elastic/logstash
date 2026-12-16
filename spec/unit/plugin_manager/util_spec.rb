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

require 'spec_helper'
require 'pluginmanager/util'

describe LogStash::PluginManager do
  describe "a logstash_plugin validation" do
    let(:plugin)  { "foo" }
    let(:version) { "9.0.0.0" }

    let(:sources) { ["https://rubygems.org"] }
    let(:options) { {:rubygems_source => sources} }

    let(:gemset)  { double("gemset") }
    let(:gemfile) { double("gemfile") }
    let(:dep)     { double("dep") }
    let(:fetcher) { double("fetcher") }

    before(:each) do
      allow(gemfile).to  receive(:gemset).and_return(gemset)
      allow(gemset).to   receive(:sources).and_return(sources)
      expect(fetcher).to receive(:spec_for_dependency).and_return([[], []])
    end

    it "should load all available sources" do
      expect(subject).to receive(:plugin_file?).and_return(false)
      expect(subject).to receive(:_gem_dependency).with(plugin, version).and_return(dep).once
      expect(Gem::SpecFetcher).to receive(:fetcher).and_return(fetcher)

      subject.logstash_plugin?(plugin, version, options)
      expect(Gem.sources.map { |source| source }).to eq(sources)
    end
  end

  describe "process alias yaml definition" do
    let(:path) { File.expand_path('plugin_aliases.yml', __dir__) }

    it "decodes correctly" do
      aliases = subject.load_aliases_definitions(path)
      expect(aliases['logstash-input-aliased_input1']).to eq('logstash-input-beats')
      expect(aliases['logstash-input-aliased_input2']).to eq('logstash-input-tcp')
      expect(aliases['logstash-filter-aliased_filter']).to eq('logstash-filter-json')
    end
  end
end
