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
require "bootstrap/rubygems"
require "stud/temporary"

describe LogStash::Rubygems do
  describe ".unpack" do
    let(:gem_file) { File.expand_path("../../support/pack/valid-pack/logstash/valid-pack/logstash-input-packtest-0.0.1.gem", __dir__) }

    it "writes the packaged gemspec into the unpacked directory" do
      Stud::Temporary.directory do |dir|
        package, path = described_class.unpack(gem_file, dir)
        gemspec = File.join(path, "#{package.spec.name}.gemspec")

        expect(File).to exist(gemspec)
        loaded = Gem::Specification.load(gemspec)
        expect(loaded.name).to eq(package.spec.name)
        expect(loaded.version).to eq(package.spec.version)
        expect(loaded.runtime_dependencies).to eq(package.spec.runtime_dependencies)
      end
    end
  end
end
