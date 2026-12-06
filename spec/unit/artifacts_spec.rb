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

require "fileutils"
require "rake"
require "tmpdir"

describe "release artifact file selection" do
  let(:artifact) do
    rakefile = File.expand_path("../../rakelib/artifacts.rake", __dir__)
    tasks = Module.new
    Rake.with_application { load rakefile, tasks }
    Object.new.extend(tasks)
  end

  [:default_exclude_paths, :oss_exclude_paths].each do |exclusions|
    it "omits JRuby RI documentation with #{exclusions}" do
      documentation = [
        "vendor/jruby/share/ri",
        "vendor/jruby/share/ri/3.4/system/Array/cdesc-Array.ri"
      ]
      runtime_files = [
        "vendor/jruby/bin/.jruby.module_opts",
        "vendor/jruby/lib/jruby.jar",
        "vendor/jruby/lib/ruby/stdlib/rdoc/ri/driver.rb",
        "vendor/bundle/jruby/3.4.0/gems/example-1.0/lib/example.rb"
      ]

      Dir.mktmpdir do |directory|
        Dir.chdir(directory) do
          (documentation.drop(1) + runtime_files).each do |path|
            FileUtils.mkdir_p(File.dirname(path))
            FileUtils.touch(path)
          end

          selected = artifact.send(:files, artifact.send(exclusions)).to_a
          expect(selected & documentation).to be_empty
          expect(selected).to include(*runtime_files)
        end
      end
    end
  end
end
