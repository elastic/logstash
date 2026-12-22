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
require "stud/temporary"
require "logstash/inputs/generator"
require "logstash/config/source/local"
require "logstash/ssl_file_tracker"
require_relative "../support/mocks_classes"
require "fileutils"
require_relative "../support/helpers"
require_relative "../support/matchers"
require 'timeout'

java_import org.logstash.Timestamp

describe LogStash::Agent do
  shared_examples "all Agent tests" do
    let(:agent_settings) { mock_settings({}) }
    let(:agent_args) { {} }
    let(:pipeline_settings) { agent_settings.clone }
    let(:pipeline_args) { {} }
    let(:default_pipeline_id) { agent_settings.get("pipeline.id") }
    let(:config_string) { "input { } filter { } output { }" }
    let(:config_file) { Stud::Temporary.pathname }
    let(:config_file_txt) { config_string }
    let(:default_source_loader) do
      sl = LogStash::Config::SourceLoader.new
      sl.add_source(LogStash::Config::Source::Local.new(agent_settings))
      sl
    end
    let(:logger) { double("logger") }
    let(:timeout) { 160 } #seconds

    subject { LogStash::Agent.new(agent_settings, default_source_loader) }

    before :each do
      # This MUST run first, before `subject` is invoked to ensure clean state
      clear_data_dir

      File.open(config_file, "w") { |f| f.puts(config_file_txt) }

      agent_args.each do |key, value|
        agent_settings.set(key, value)
        pipeline_settings.set(key, value)
      end
      pipeline_args.each do |key, value|
        pipeline_settings.set(key, value)
      end
      allow(described_class).to receive(:logger).and_return(logger)
      [:debug, :info, :error, :fatal, :trace].each {|level| allow(logger).to receive(level) }
      [:debug?, :info?, :error?, :fatal?, :trace?].each {|level| allow(logger).to receive(level) }

      allow(LogStash::WebServer).to receive(:from_settings).with(any_args).and_return(double("WebServer").as_null_object)
    end

    after :each do
      subject.shutdown
      LogStash::SETTINGS.reset

      FileUtils.rm(config_file)
      FileUtils.rm_rf(subject.id_path)
    end

    it "fallback to hostname when no name is provided" do
      expect(LogStash::Agent.new(agent_settings, default_source_loader).name).to eq(Socket.gethostname)
    end

    describe "adding a new pipeline" do
      let(:agent_args) { { "config.string" => config_string } }

      context "when plugin configuration is invalid" do
        let(:config_string) { 'input { generator { unknown_setting => true } } output { }' }

        it "reports the action and wrapped error without either backtrace by default" do
          expect(subject.converge_state_and_update).not_to be_a_successful_converge
          expect(logger).to have_received(:error).with("Failed to execute action", anything) do |_, details|
            expect(details[:action]).to be_a(LogStash::PipelineAction::Create)
            expect(details[:message]).to include("Unable to configure plugins")
            expect(details[:cause]).to include(:exception, :message)
            expect(details).not_to have_key(:backtrace)
            expect(details[:cause]).not_to have_key(:backtrace)
          end
        end

        it "includes both backtraces at debug level" do
          allow(logger).to receive(:debug?).and_return(true)
          subject.converge_state_and_update
          expect(logger).to have_received(:error).with("Failed to execute action", anything) do |_, details|
            expect(details[:backtrace]).not_to be_empty
            expect(details[:cause][:backtrace]).not_to be_empty
          end
        end
      end

      it "omits the backtrace for a direct configuration error" do
        allow(LogStash::JavaPipeline).to receive(:new).and_raise(LogStash::ConfigurationError, "invalid configuration")
        subject.converge_state_and_update
        expect(logger).to have_received(:error).with("Failed to execute action", anything) do |_, details|
          expect(details[:message]).to eq("invalid configuration")
          expect(details).not_to have_key(:backtrace)
        end
      end

      it "keeps reload configuration backtraces only in the failure result by default" do
        action = LogStash::PipelineAction::Reload.new(double(:pipeline_id => :main), nil)
        registry = subject.instance_variable_get(:@pipelines_registry)
        allow(registry).to receive(:get_pipeline).with(:main).and_return(double(:reloadable? => true))
        allow(LogStash::AbstractPipeline).to receive(:new).and_raise(LogStash::ConfigurationError, "invalid reload")
        result = subject.send(:converge_state_with_resolved_actions, [action])
        expect(result.failed_actions[action].backtrace).not_to be_empty
        expect(logger).to have_received(:error).with("Failed to execute action", anything) do |_, details|
          expect(details[:message]).to eq("invalid reload")
          expect(details).not_to have_key(:backtrace)
        end
      end

      it "keeps both backtraces for unexpected plugin failures" do
        cause = java.lang.RuntimeException.new("unexpected failure")
        error = java.lang.IllegalStateException.new("Unable to configure plugins", cause)
        allow(LogStash::JavaPipeline).to receive(:new).and_raise(error)
        subject.converge_state_and_update
        expect(logger).to have_received(:error).with("Failed to execute action", anything) do |_, details|
          expect(details[:backtrace]).not_to be_empty
          expect(details[:cause][:backtrace]).not_to be_empty
        end
      end

      it "should delegate settings to new pipeline" do
        expect(LogStash::JavaPipeline).to receive(:new) do |arg1, arg2|
          expect(arg1.to_s).to eq(config_string)
          expect(arg2.to_hash).to include(agent_args)
        end
        subject.converge_state_and_update
      end
    end

    describe "#id" do
      let(:id_file_data) { File.open(subject.id_path) {|f| f.read } }

      it "should return a UUID" do
        expect(subject.id).to be_a(String)
        expect(subject.id.size).to be > 0
      end

      it "should write out the persistent UUID" do
        expect(id_file_data).to eql(subject.id)
      end
    end

    describe "ephemeral_id" do
      it "create a ephemeral id at creation time" do
        expect(subject.ephemeral_id).to_not be_nil
      end
    end

    describe "#execute" do
      let(:config_string) { "input { generator { id => 'old'} } output { }" }
      let(:mock_config_pipeline) { mock_pipeline_config(:main, config_string, pipeline_settings) }

      let(:source_loader) { TestSourceLoader.new(mock_config_pipeline) }
      subject { described_class.new(agent_settings, source_loader) }

      before :each do
        allow(subject).to receive(:start_webserver).and_return(false)
        allow(subject).to receive(:stop_webserver).and_return(false)
      end

      context "when auto_reload is false" do
        let(:agent_args) { { "config.reload.automatic" => false, "path.config" => config_file } }

        context "verify settings" do
          it "should not auto reload" do
            expect(subject.settings.get("config.reload.automatic")).to eq(false)
          end
        end

        context "if state is clean" do
          before :each do
            allow(subject).to receive(:running_user_defined_pipelines?).and_return(true)
            allow(subject).to receive(:no_pipeline?).and_return(false)
          end

          it "should not converge state more than once" do
            expect(subject).to receive(:converge_state_and_update).once
            t = Thread.new { subject.execute }

            Stud.stop!(t)
            t.join
            subject.shutdown
          end
        end

        context "when calling reloading a pipeline" do
          context "with a config that contains reload incompatible plugins" do
            let(:second_pipeline_config) { "input { stdin {} } filter { } output { }" }
            let(:mock_second_pipeline_config) { mock_pipeline_config(:main, second_pipeline_config, pipeline_settings) }

            let(:source_loader) { TestSequenceSourceLoader.new(mock_config_pipeline, mock_second_pipeline_config)}

            it "does not upgrade the new config" do
              t = Thread.new { subject.execute }
              wait(timeout)
                  .for { subject.running_pipelines? && subject.running_pipelines.values.first.ready? }
                  .to eq(true)
              expect(subject.converge_state_and_update).not_to be_a_successful_converge
              expect(subject).to have_running_pipeline?(mock_config_pipeline)

              Stud.stop!(t)
              t.join
              subject.shutdown
            end
          end

          context "with a config that does not contain reload incompatible plugins" do
            let(:second_pipeline_config) { "input { generator { } } filter { } output { }" }
            let(:mock_second_pipeline_config) { mock_pipeline_config(:main, second_pipeline_config, pipeline_settings) }

            let(:source_loader) { TestSequenceSourceLoader.new(mock_config_pipeline, mock_second_pipeline_config)}

            it "updates to the new config without stopping logstash" do
              t = Thread.new { subject.execute }
              Timeout.timeout(timeout) do
                sleep(0.1) until subject.running_pipelines_count > 0 && subject.running_pipelines.values.first.ready?
              end

              expect(subject.converge_state_and_update).to be_a_successful_converge
              expect(subject).to have_running_pipeline?(mock_second_pipeline_config)

              # Previously `transition_to_stopped` would be called - the loading pipeline would
              # not be detected in the `while !Stud.stop?` loop in agent#execute, and the method would
              # exit prematurely
              joined = t.join(1)
              expect(joined).to be(nil)
              Stud.stop!(t)
              t.join
            end
          end
        end
        context "when calling reload_state!" do
          context "with a pipeline with auto reloading turned off" do
            let(:second_pipeline_config) { "input { generator { } } filter { } output { }" }
            let(:pipeline_args) { { "pipeline.reloadable" => false } }
            let(:mock_second_pipeline_config) { mock_pipeline_config(:main, second_pipeline_config, mock_settings(pipeline_args)) }

            let(:source_loader) { TestSequenceSourceLoader.new(mock_config_pipeline, mock_second_pipeline_config)}

            it "does not try to reload the pipeline" do
              t = Thread.new { subject.execute }
              Timeout.timeout(timeout) do
                sleep(0.1) until subject.running_pipelines? && subject.running_pipelines.values.first.running?
              end
              expect(subject.converge_state_and_update).not_to be_a_successful_converge
              expect(subject).to have_running_pipeline?(mock_config_pipeline)

              Stud.stop!(t)
              t.join
              subject.shutdown
            end
          end

          context "with a pipeline with auto reloading turned on" do
            let(:second_pipeline_config) { "input { generator { id => 'second' } } filter { } output { }" }
            let(:pipeline_args) { { "pipeline.reloadable" => true } }
            let(:mock_second_pipeline_config) { mock_pipeline_config(:main, second_pipeline_config, mock_settings(pipeline_args)) }
            let(:source_loader) { TestSequenceSourceLoader.new(mock_config_pipeline, mock_second_pipeline_config)}

            it "tries to reload the pipeline" do
              t = Thread.new { subject.execute }
              Timeout.timeout(timeout) do
                sleep(0.1) until subject.running_pipelines? && subject.running_pipelines.values.first.running?
              end

              expect(subject.converge_state_and_update).to be_a_successful_converge
              expect(subject).to have_running_pipeline?(mock_second_pipeline_config)

              Stud.stop!(t)
              t.join
              subject.shutdown
            end
          end
        end
      end
    end

    describe "Environment Variables In Configs" do
      let(:temporary_file) { Stud::Temporary.file.path }

      let(:pipeline_config) { "input { generator { message => '${FOO}-bar' count => 1 } } filter { } output { file { path => '#{temporary_file}' } }" }
      let(:agent_args) { {
        "config.reload.automatic" => false,
        "config.reload.interval" => "10ms",
        "config.string" => pipeline_config
      } }

      let(:source_loader) {
        TestSourceLoader.new(mock_pipeline_config(default_pipeline_id, pipeline_config))
      }

      subject { described_class.new(mock_settings(agent_args), source_loader) }

      after do
        subject.shutdown
      end

      context "environment variable templating" do
        before :each do
          @foo_content = ENV["FOO"]
          ENV["FOO"] = "foo"
        end

        after :each do
          ENV["FOO"] = @foo_content
        end

        it "are evaluated at plugins creation" do
          expect(subject.converge_state_and_update).to be_a_successful_converge

          # Since the pipeline is running in another threads
          # the content of the file wont be instant.
          Timeout.timeout(timeout) do
            sleep(0.1) until ::File.size(temporary_file) > 0
          end
          json_document = LogStash::Json.load(File.read(temporary_file).chomp)
          expect(json_document["message"]).to eq("foo-bar")
        end
      end

      context "referenced environment variable does not exist" do
        it "does not converge the pipeline" do
          expect(subject.converge_state_and_update).not_to be_a_successful_converge
        end
      end
    end

    describe "#upgrade_pipeline" do
      let(:pipeline_config) { "input { generator {} } filter { } output { }" }
      let(:pipeline_args) { { "pipeline.workers" => 4 } }
      let(:mocked_pipeline_config) { mock_pipeline_config(default_pipeline_id, pipeline_config, mock_settings(pipeline_args))}

      let(:new_pipeline_config) { "input generator {} } output { }" }
      let(:mocked_new_pipeline_config) { mock_pipeline_config(default_pipeline_id, new_pipeline_config, mock_settings(pipeline_args))}
      let(:source_loader) { TestSequenceSourceLoader.new(mocked_pipeline_config, mocked_new_pipeline_config)}

      subject { described_class.new(agent_settings, source_loader) }

      before(:each) do
        # Run the initial config
        expect(subject.converge_state_and_update).to be_a_successful_converge
      end

      after(:each) do
        # new pipelines will be created part of the upgrade process so we need
        # to close any initialized pipelines
        subject.shutdown
      end

      context "when the upgrade contains a bad environment variable" do
        let(:new_pipeline_config) { "input { generator {} } filter { if '${NOEXIST}' { mutate { add_tag => 'x' } } } output { }" }

        it "leaves the state untouched" do
          expect(subject.converge_state_and_update).not_to be_a_successful_converge
          expect(subject.get_pipeline(default_pipeline_id).config_str).to eq(pipeline_config)
        end
      end

      context "when the upgrade fails" do
        it "leaves the state untouched" do
          expect(subject.converge_state_and_update).not_to be_a_successful_converge
          expect(subject.get_pipeline(default_pipeline_id).config_str).to eq(pipeline_config)
        end

        # TODO(ph): This valid?
        xcontext "and current state is empty" do
          it "should not start a pipeline" do
            expect(subject).to_not receive(:start_pipeline)
            subject.send(:"reload_pipeline!", default_pipeline_id)
          end
        end
      end

      context "when the upgrade succeeds" do
        let(:new_config) { "input { generator { id => 'abc' count => 1000000 } } output { }" }
        let(:mocked_new_pipeline_config) { mock_pipeline_config(default_pipeline_id, new_config, mock_settings(pipeline_args)) }

        it "updates the state" do
          expect(subject.converge_state_and_update).to be_a_successful_converge
          expect(subject.get_pipeline(default_pipeline_id).config_str).to eq(new_config)
        end

        it "starts the pipeline" do
          expect(subject.converge_state_and_update).to be_a_successful_converge
          expect(subject.get_pipeline(default_pipeline_id).running?).to be_truthy
        end
      end
    end

    describe "#stop_pipeline" do
      let(:config_string) { "input { generator { id => 'old'} } output { }" }
      let(:mock_config_pipeline) { mock_pipeline_config(:main, config_string, pipeline_settings) }
      let(:source_loader) { TestSourceLoader.new(mock_config_pipeline) }
      subject { described_class.new(agent_settings, source_loader) }

      before(:each) do
        expect(subject.converge_state_and_update).to be_a_successful_converge
        expect(subject.get_pipeline('main').running?).to be_truthy
      end

      after(:each) do
        subject.shutdown
      end

      context "when agent stops the pipeline" do
        it "should stop successfully", :aggregate_failures do
          converge_result = subject.stop_pipeline('main')

          expect(converge_result).to be_a_successful_converge
          expect(subject.get_pipeline('main').stopped?).to be_truthy
        end
      end
    end

    context "#started_at" do
      it "return the start time when the agent is started" do
        expect(described_class::STARTED_AT).to be_kind_of(Time)
      end
    end

    context "#uptime" do
      it "return the number of milliseconds since start time" do
        expect(subject.uptime).to be >= 0
      end
    end

    context "metrics after config reloading" do
      let(:initial_generator_threshold) { 1000 }
      let(:original_config_output) { Stud::Temporary.pathname }
      let(:new_config_output) { Stud::Temporary.pathname }

      let(:config_file_txt) { "input { generator { count => #{initial_generator_threshold * 2} } } output { file { path => '#{original_config_output}'} }" }

      let(:agent_args) do
        {
          "metric.collect" => true,
          "path.config" => config_file
        }
      end

      subject { described_class.new(agent_settings, default_source_loader) }

      let(:agent_thread) do
        # subject has to be called for the first time outside the thread because it could create a race condition
        # with subsequent subject calls
        s = subject
        Thread.new { s.execute }
      end

      before(:each) do
        @abort_on_exception = Thread.abort_on_exception
        Thread.abort_on_exception = true

        agent_thread

        # wait for some events to reach the dummy_output
        Timeout.timeout(timeout) do
          # wait for file existence otherwise it will raise exception on Windows
          sleep(0.3) until ::File.exist?(original_config_output)
          sleep(0.3) until IO.readlines(original_config_output).size > initial_generator_threshold
        end

        # write new config
        File.open(config_file, "w") { |f| f.write(new_config) }
      end

      after :each do
        begin
          Stud.stop!(agent_thread) rescue nil # it may be dead already
          agent_thread.join
          subject.shutdown

          FileUtils.rm(original_config_output)
          FileUtils.rm(new_config_output) if File.exist?(new_config_output)
        rescue
            #don't care about errors here.
        ensure
          Thread.abort_on_exception = @abort_on_exception
        end
      end

      context "when reloading a good config" do
        let(:new_config_generator_counter) { 500 }
        let(:new_config) { "input { generator { count => #{new_config_generator_counter} } } output { file { path => '#{new_config_output}'} }" }

        before :each do
          subject.converge_state_and_update

          # wait for file existence otherwise it will raise exception on Windows
          wait(timeout)
            .for { ::File.exist?(new_config_output) && !::File.read(new_config_output).chomp.empty? }
            .to eq(true)
          # ensure the converge_state_and_update method has updated metrics by
          # invoking the mutex
          subject.running_pipelines?
        end

        it "resets the pipeline metric collector" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:events][:in].value
          expect(value).to be <= new_config_generator_counter
        end

        it "does not reset the global event count" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/events")[:stats][:events][:in].value
          expect(value).to be > initial_generator_threshold
        end

        it "does not reset the global flow metrics" do
          snapshot = subject.metric.collector.snapshot_metric
          subject.capture_flow_metrics

          flow_metrics = snapshot.metric_store.get_with_path("/stats/flow")[:stats][:flow]

          input_throughput_current = flow_metrics[:input_throughput].value.get("current")
          input_throughput_lifetime = flow_metrics[:input_throughput].value.get("lifetime")
          filter_throughput_current = flow_metrics[:filter_throughput].value.get("current")
          filter_throughput_lifetime = flow_metrics[:filter_throughput].value.get("lifetime")
          worker_concurrency_current = flow_metrics[:worker_concurrency].value.get("current")
          worker_concurrency_lifetime = flow_metrics[:worker_concurrency].value.get("lifetime")

          # rates depend on [events/wall-clock time], the expectation is non-zero values
          expect(input_throughput_current).to be > 0
          expect(input_throughput_lifetime).to be > 0
          expect(filter_throughput_current).to be > 0
          expect(filter_throughput_lifetime).to be > 0
          expect(worker_concurrency_current).to be > 0
          expect(worker_concurrency_lifetime).to be > 0
        end

        it "increases the successful reload count" do
          skip("This test fails randomly, tracked in https://github.com/elastic/logstash/issues/8005")
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:successes].value
          expect(value).to eq(1)
          instance_value = snapshot.metric_store.get_with_path("/stats")[:stats][:reloads][:successes].value
          expect(instance_value).to eq(1)
        end

        it "does not set the failure reload timestamp" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:last_failure_timestamp].value
          expect(value).to be(nil)
        end

        it "sets the success reload timestamp" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:last_success_timestamp].value
          expect(value).to be_a(Timestamp)
        end

        it "does not set the last reload error" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:last_error].value
          expect(value).to be(nil)
        end
      end

      context "when reloading a bad config" do
        let(:new_config) { "input { generator { count => " }
        before(:each) { subject.converge_state_and_update }

        it "does not increase the successful reload count" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:successes].value
          expect(value).to eq(0)
        end

        it "does not set the successful reload timestamp" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:last_success_timestamp].value
          expect(value).to be(nil)
        end

        it "sets the failure reload timestamp" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:last_failure_timestamp].value
          expect(value).to be_a(Timestamp)
        end

        it "sets the last reload error" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:last_error].value
          expect(value).to be_a(Hash)
          expect(value).to include(:message, :backtrace)
        end

        it "increases the failed reload count" do
          snapshot = subject.metric.collector.snapshot_metric
          value = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads][:failures].value
          expect(value).to be > 0
        end
      end

      context "when reloading a config that raises exception on pipeline.run" do
        let(:new_config) { "input { generator { count => 10000 } } output { null {} }" }
        let(:agent_args) do
          {
            "config.reload.automatic" => false,
            "pipeline.batch.size" => 1,
            "metric.collect" => true,
            "path.config" => config_file
          }
        end

        class BrokenGenerator < LogStash::Inputs::Generator
          def register
            raise ArgumentError
          end
        end

        before :each do
          allow(LogStash::Plugin).to receive(:lookup).with("input", "generator").and_return(BrokenGenerator)
        end

        it "does not increase the successful reload count" do
          expect { subject.converge_state_and_update }.to_not change {
            snapshot = subject.metric.collector.snapshot_metric
            reload_metrics = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads]
            reload_metrics[:successes].value
          }
        end

        it "increases the failures reload count" do
          expect { subject.converge_state_and_update }.to change {
            snapshot = subject.metric.collector.snapshot_metric
            reload_metrics = snapshot.metric_store.get_with_path("/stats/pipelines")[:stats][:pipelines][:main][:reloads]
            reload_metrics[:failures].value
          }.by(1)
        end
      end
    end
  end

  # running all agent tests both using memory and persisted queue is important to make sure we
  # don't introduce regressions in the queue/pipeline initialization sequence which typically surface
  # in agent tests and in particular around config reloading

  describe "using memory queue" do
    it_behaves_like "all Agent tests" do
      let(:agent_settings) { mock_settings("queue.type" => "memory") }
    end
  end

  describe "using persisted queue" do
    it_behaves_like "all Agent tests" do
      let(:agent_settings) { mock_settings("queue.type" => "persisted", "queue.drain" => true,
                                           "queue.page_capacity" => "8mb", "queue.max_bytes" => "64mb") }
    end
  end

  describe "#ssl_file_tracker" do
    before :each do
      allow(LogStash::WebServer).to receive(:from_settings).with(any_args).and_return(double("WebServer").as_null_object)
    end

    it "exposes the tracker passed to the constructor" do
      tracker = double("ssl_file_tracker").as_null_object
      agent = described_class.new(mock_settings({}), nil, tracker)
      expect(agent.ssl_file_tracker).to be(tracker)
      agent.shutdown
    end

    it "is nil when no tracker is passed" do
      agent = described_class.new(mock_settings({}), nil)
      expect(agent.ssl_file_tracker).to be_nil
      agent.shutdown
    end
  end

  describe "#converge_reload_ssl" do
    let(:pipeline_config) { mock_pipeline_config(:main, "input { dummyblockinginput {} } output { null {} }") }

    before :each do
      allow(LogStash::WebServer).to receive(:from_settings).with(any_args).and_return(double("WebServer").as_null_object)
    end

    context "when ssl reload is disabled" do
      let(:agent) { described_class.new(mock_settings({}), nil) }

      after :each do
        agent.shutdown
      end

      it "returns nil without checking for stale certs" do
        expect(agent.send(:converge_reload_ssl, [pipeline_config])).to be_nil
      end
    end

    context "when ssl reload is enabled" do
      let(:tracker) { LogStash::SslFileTracker.new(org.logstash.common.FileWatchService.create) }
      let(:agent) { described_class.new(mock_settings("config.reload.automatic" => true), nil, tracker) }

      after :each do
        agent.shutdown
      end

      it "returns nil when no pipelines are stale" do
        allow(agent.ssl_file_tracker).to receive(:refresh_pipeline_symlink_stamps)
        allow(agent.ssl_file_tracker).to receive(:stale_pipeline_ids).and_return([])
        expect(agent.send(:converge_reload_ssl, [pipeline_config])).to be_nil
      end

      it "returns nil when stale pipeline has no matching config" do
        allow(agent.ssl_file_tracker).to receive(:refresh_pipeline_symlink_stamps)
        allow(agent.ssl_file_tracker).to receive(:stale_pipeline_ids).and_return([:other_pipeline])
        expect(agent.send(:converge_reload_ssl, [pipeline_config])).to be_nil
      end

      it "dispatches a Reload action for each stale pipeline" do
        allow(agent.ssl_file_tracker).to receive(:refresh_pipeline_symlink_stamps)
        allow(agent.ssl_file_tracker).to receive(:stale_pipeline_ids).and_return([:main])
        expect(agent).to receive(:converge_state_with_resolved_actions) do |actions|
          expect(actions.size).to eq(1)
          expect(actions.first).to be_a(LogStash::PipelineAction::Reload)
          expect(actions.first.pipeline_id).to eq(:main)
        end
        agent.send(:converge_reload_ssl, [pipeline_config])
      end

      it "only reloads pipelines that are both stale and present in the config" do
        other_config = mock_pipeline_config(:other, "input { dummyblockinginput {} } output { null {} }")
        allow(agent.ssl_file_tracker).to receive(:refresh_pipeline_symlink_stamps)
        allow(agent.ssl_file_tracker).to receive(:stale_pipeline_ids).and_return([:main, :missing])
        expect(agent).to receive(:converge_state_with_resolved_actions) do |actions|
          expect(actions.map(&:pipeline_id)).to eq([:main])
        end
        agent.send(:converge_reload_ssl, [pipeline_config, other_config])
      end
    end
  end

  describe "TLS cert check in converge_state_and_update" do
    let(:pipeline_config) { mock_pipeline_config(:main, "input { dummyblockinginput {} } output { null {} }") }
    let(:source_loader) { TestSourceLoader.new(pipeline_config) }
    let(:agent) { described_class.new(mock_settings("config.reload.automatic" => true), source_loader) }

    before :each do
      allow(LogStash::WebServer).to receive(:from_settings).with(any_args).and_return(double("WebServer").as_null_object)
    end

    after :each do
      agent.shutdown
    end

    it "calls converge_reload_ssl on every converge cycle" do
      expect(agent).to receive(:converge_reload_ssl).and_call_original
      agent.converge_state_and_update
    end

    it "calls converge_reload_ssl even when config convergence had pipeline actions" do
      allow(agent).to receive(:resolve_actions_and_converge_state) do
        result = LogStash::ConvergeResult.new(1)
        result.add(double("action"), LogStash::ConvergeResult::SuccessfulAction.new)
        result
      end
      expect(agent).to receive(:converge_reload_ssl).and_call_original
      agent.converge_state_and_update
    end
  end

  describe "#merge_converge_results" do
    before :each do
      allow(LogStash::WebServer).to receive(:from_settings).with(any_args).and_return(double("WebServer").as_null_object)
    end

    let(:agent) { described_class.new(mock_settings({}), nil) }

    after :each do
      agent.shutdown
    end

    def make_result(total, successful: [], failed: [])
      result = LogStash::ConvergeResult.new(total)
      successful.each { |action| result.add(action, LogStash::ConvergeResult::SuccessfulAction.new) }
      failed.each     { |action| result.add(action, LogStash::ConvergeResult::FailedAction.new("error")) }
      result
    end

    it "combines total counts from both results" do
      a1 = double("action1")
      a2 = double("action2")
      a3 = double("action3")
      r1 = make_result(2, successful: [a1], failed: [a2])
      r2 = make_result(1, successful: [a3])
      merged = agent.send(:merge_converge_results, r1, r2)
      expect(merged.total).to eq(3)
    end

    it "includes successful actions from both results" do
      a1 = double("action1")
      a2 = double("action2")
      r1 = make_result(1, successful: [a1])
      r2 = make_result(1, successful: [a2])
      merged = agent.send(:merge_converge_results, r1, r2)
      expect(merged.successful_actions.keys).to contain_exactly(a1, a2)
    end

    it "includes failed actions from both results" do
      a1 = double("action1")
      a2 = double("action2")
      r1 = make_result(1, failed: [a1])
      r2 = make_result(1, failed: [a2])
      merged = agent.send(:merge_converge_results, r1, r2)
      expect(merged.failed_actions.keys).to contain_exactly(a1, a2)
    end
  end
end
