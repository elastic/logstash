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
require "json-schema"
require "sinatra"
require "logstash/api/modules/node"
require "logstash/pipeline_action/reload"

describe LogStash::Api::Modules::Node do
  include_context "api setup"
  include_examples "not found"

  describe "POST /pipelines/:id/_reload" do
    it "reloads only the requested pipeline and returns the action results" do
      main_before = @agent.get_pipeline(:main)
      secondary_before = @agent.get_pipeline(:secondary)

      post "/pipelines/secondary/_reload"

      expect(last_response).to be_ok
      expect(@agent.get_pipeline(:main)).to equal(main_before)
      expect(@agent.get_pipeline(:secondary)).not_to equal(secondary_before)

      response = JSON.parse(last_response.body)
      expect(response).to include(
        "success" => true,
        "failed_actions" => [],
        "successful_actions" => [
          {
            "id" => "secondary",
            "action_type" => LogStash::PipelineAction::Reload.to_s
          }
        ]
      )
    end

    it "returns 404 for an unknown pipeline" do
      post "/pipelines/unknown/_reload"

      expect(last_response.status).to eq(404)
    end

    it "returns structured details for failed reloads" do
      action = LogStash::PipelineAction::Reload.new(@agent.get_pipeline(:secondary).pipeline_config, nil)
      converge_result = LogStash::ConvergeResult.new(1)
      converge_result.add(action, LogStash::ConvergeResult::FailedAction.new("reload rejected"))
      allow(@agent).to receive(:reload_pipeline).with(:secondary).and_return(converge_result)

      post "/pipelines/secondary/_reload"

      expect(last_response).to be_ok
      response = JSON.parse(last_response.body)
      expect(response).to include(
        "success" => false,
        "failed_actions" => [
          {
            "id" => "secondary",
            "action_type" => LogStash::PipelineAction::Reload.to_s,
            "message" => "reload rejected"
          }
        ],
        "successful_actions" => []
      )
    end
  end

  describe "#hot threads" do
    before(:all) do
      get "/hot_threads"
    end

    it "respond OK" do
      expect(last_response).to be_ok
    end

    it "should return a JSON object" do
      expect(JSON::Validator.validate({}, last_response.body)).to eq(true)
    end

    context "#threads count" do
      before(:all) do
        get "/hot_threads?threads=5"
      end

      it "should return a json payload content type" do
        expect(last_response.content_type).to eq("application/json")
      end

      it "should return information for <= # requested threads" do
        expect(JSON::Validator.fully_validate(
          {
            "properties" => {
              "hot_threads" => {
                "properties" => { "threads" => { "type" => "array", "maxItems" => 5 } }
              }
            }
          },
          last_response.body
        )).to be_empty
      end
    end

    context "broken params in URL" do
      before(:all) do
        get "/hot_threads?human=?threads=5"
      end

      it "should return http status 400" do
        expect(last_response.status).to eq(400)
      end
    end

    context "when asking for human output" do
      [
        "/hot_threads?human",
        "/hot_threads?human=true",
        "/hot_threads?human=1",
        "/hot_threads?human=t",
      ].each do |path|
        before(:all) do
          get path
        end

        it "should return a text/plain content type" do
          expect(last_response.content_type).to eq("text/plain;charset=utf-8")
        end

        it "should return a plain text payload" do
          expect {JSON::Validator.fully_validate({}, payload)}.to raise_error
        end
      end
    end

    context "When asking for human output and threads count" do
      before(:all) do
        # Make sure we have enough threads for this to work.
        @threads = []
        5.times { @threads << Thread.new { loop {} } }

        get "/hot_threads?human=t&threads=2"
      end

      after(:all) do
        @threads.each { |t| t.kill } rescue nil
      end

      it "should return information for <= # requested threads" do
        expect(last_response.body.scan(/thread name/).size).to eq(2)
      end
    end

    context "when not asking for human output" do
      [
        "/hot_threads?human=false",
        "/hot_threads?human=0",
        "/hot_threads?human=f",
      ].each do |path|
        before(:all) do
          get path
        end

        it "should return a json payload content type" do
          expect(last_response.content_type).to eq("application/json")
        end

        it "should return a json payload" do
          expect(JSON::Validator.validate({}, last_response.body)).to eq(true)
        end
      end
    end

    describe "Generic JSON testing" do
      extend ResourceDSLMethods

      root_structure = {
        "pipelines" => {
          "main" => {
            "ephemeral_id" => String,
            "workers" => Numeric,
            "batch_size" => Numeric,
            "batch_delay" => Numeric,
            "dead_letter_queue_enabled" => Boolean
          }
        },
        "os" => {
          "name" => String,
          "arch" => String,
          "version" => String,
          "available_processors" => Numeric
        },
        "jvm" => {
          "pid" => Numeric,
          "version" => String,
          "vm_name" => String,
          "vm_version" => String,
          "vm_vendor" => String,
          "start_time_in_millis" => Numeric,
          "mem" => {
            "heap_init_in_bytes" => Numeric,
            "heap_max_in_bytes" => Numeric,
            "non_heap_init_in_bytes" => Numeric,
            "non_heap_max_in_bytes" => Numeric
        },
        "gc_collectors" => Array
        },
        "hot_threads" => {
          "time" => String,
          "busiest_threads" => Numeric,
          "threads" => Array
        }
      }

      test_api_and_resources(root_structure, :exclude_from_root => ["hot_threads"])
    end
  end
end
