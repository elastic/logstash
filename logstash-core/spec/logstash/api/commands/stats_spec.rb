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

describe LogStash::Api::Commands::Stats do
  # enable PQ to ensure PQ-related metrics are present
  include_context "api setup", {"queue.type" => "persisted"}

  it "samples persisted queue statistics without modifying the stored gauges" do
    capacity = { :queue_size_in_bytes => 10, :max_queue_size_in_bytes => 100 }.freeze
    queue = { :events => 1, :capacity => capacity }.freeze
    summary = { :type => "persisted", :events_count => 7, :queue_size_in_bytes => 250, :max_queue_size_in_bytes => 1000 }

    result = described_class::PluginsStats.queue_stats(queue, summary)

    expect(result[:events]).to eq(7)
    expect(result[:capacity]).to include(:queue_size_in_bytes => 250, :max_queue_size_in_bytes => 1000)
  end

  let(:report_method) { :run }
  let(:extended_pipeline) { nil }
  let(:opts) { {} }
  subject(:report) do
    factory = ::LogStash::Api::CommandFactory.new(LogStash::Api::Service.new(@agent))
    if extended_pipeline
      factory.build(:stats).send(report_method, "main", extended_pipeline, opts)
    else
      factory.build(:stats).send(report_method)
    end
  end

  let(:report_class) { described_class }

  describe "#plugins_stats_report" do
    let(:report_method) { :plugins_stats_report }
    # Enforce just the structure
    let(:extended_pipeline) {
      {
      :queue => "fake_queue",
      :hash => "fake_hash",
      :ephemeral_id => "fake_epehemeral_id",
      :vertices => "fake_vertices"
      }
    }
    # TODO pass in a real sample vertex
#    let(:opts) {
#      {
#        :vertices => "fake vertices"
#      }
#    }
    it "check keys" do
      expect(report.keys).to include(
        :queue,
        :hash,
        :ephemeral_id,
        # TODO re-add vertices -- see above
#        :vertices
      )
    end
  end

  describe "#events" do
    let(:report_method) { :events }

    it "return events information" do
      expect(report.keys).to include(
        :in,
        :filtered,
        :out,
        :duration_in_millis,
        :queue_push_duration_in_millis)
    end
  end

  describe "#metric flows" do
    let(:report_method) { :flow }

    it "should validate flow metric keys are exist" do
      expect(report.keys).to include(
                               :input_throughput,
                               :output_throughput,
                               :filter_throughput,
                               :queue_backpressure,
                               :worker_concurrency)
    end
  end

  describe "#hot_threads" do
    let(:report_method) { :hot_threads }

    it "should return hot threads information as a string" do
      expect(report.to_s).to be_a(String)
    end

    it "should return hot threads info as a hash" do
      expect(report.to_hash).to be_a(Hash)
    end
  end

  describe "memory stats" do
    let(:report_method) { :memory }

    it "return hot threads information" do
      expect(report).not_to be_empty
    end

    it "return memory information" do
      expect(report.keys).to include(
        :heap_used_percent,
        :heap_committed_in_bytes,
        :heap_max_in_bytes,
        :heap_used_in_bytes,
        :non_heap_used_in_bytes,
        :non_heap_committed_in_bytes,
        :pools
      )
    end
  end

  describe "jvm stats" do
    let(:report_method) { :jvm }

    it "return jvm information" do
      expect(report.keys).to include(
        :threads,
        :mem,
        :gc,
        :uptime_in_millis
      )
      expect(report[:threads].keys).to include(
        :count,
        :peak_count
      )
    end
  end

  describe "reloads stats" do
    let(:report_method) { :reloads }

    it "return reloads information" do
      expect(report.keys).to include(
      :successes,
      :failures,
      )
    end
  end

  describe "pipeline stats" do
    let(:report_method) { :pipeline }
    it "returns information on existing pipeline" do
      expect(report.keys).to include(:main)
    end
    context "for each pipeline" do
      it "returns information on pipeline" do
        expect(report[:main].keys).to include(
          :events,
          :flow,
          :plugins,
          :reloads,
          :queue,
          :pipeline
        )
      end
      it "returns event information" do
        expect(report[:main][:events].keys).to include(
          :in,
          :filtered,
          :duration_in_millis,
          :out,
          :queue_push_duration_in_millis
        )
      end
      it "returns flow metric information" do
        expect(report[:main][:flow].keys).to include(
                                                 :output_throughput,
                                                 :filter_throughput,
                                                 :queue_backpressure,
                                                 :worker_concurrency,
                                                 :worker_utilization,
                                                 :input_throughput,
                                                 :queue_persisted_growth_bytes,
                                                 :queue_persisted_growth_events
                                               )
      end
      it "returns queue metric information" do
        expect(report[:main][:queue].keys).to include(
                                               :capacity,
                                               :events,
                                               :type,
                                               :data)
        expect(report[:main][:queue][:capacity].keys).to include(
                                                           :page_capacity_in_bytes,
                                                           :max_queue_size_in_bytes,
                                                           :queue_size_in_bytes,
                                                           :max_unread_events)
        expect(report[:main][:queue][:data].keys).to include(
                                                           :storage_type,
                                                           :path,
                                                           :free_space_in_bytes)
      end
    end
    context "when using multiple pipelines" do
      before(:each) do
        expect(LogStash::Config::PipelinesInfo).to receive(:format_pipelines_info).and_return([
          {"id" => :main},
          {"id" => :secondary},
        ])
      end
      it "contains metrics for all pipelines" do
        expect(report.keys).to include(:main, :secondary)
      end
    end
  end

  describe "error logging" do
    let(:metric_not_found) { LogStash::Instrument::MetricStore::MetricNotFound }
    let(:logger) { double("logger").as_null_object }
    let(:stats) { ::LogStash::Api::CommandFactory.new(LogStash::Api::Service.new(@agent)).build(:stats) }

    before(:each) do
      allow(described_class).to receive(:logger).and_return(logger)
      allow(stats).to receive(:logger).and_return(logger)
    end

    describe "#pipeline" do
      context "when the requested pipeline does not exist" do
        it "logs at debug and returns an empty map" do
          expect(stats.pipeline("does_not_exist")).to eq({})
          expect(logger).to have_received(:debug).with("Pipeline stats requested for unknown pipeline",
                                                       hash_including(:pipeline_id => "does_not_exist"))
          expect(logger).not_to have_received(:warn)
        end
      end

      context "when metrics are missing for an existing pipeline" do
        before(:each) do
          allow(stats).to receive(:plugins_stats_report).and_raise(metric_not_found, "missing sub-metric")
        end

        it "logs at warn with diagnostics and returns an empty map" do
          expect(stats.pipeline("main")).to eq({})
          expect(logger).to have_received(:warn).with("Failed to collect pipeline stats",
                                                      hash_including(:pipeline_id => "main",
                                                                     :exception => metric_not_found,
                                                                     :message => "missing sub-metric",
                                                                     :backtrace => kind_of(Array)))
        end
      end

      context "when reporting an existing pipeline raises an unexpected error" do
        before(:each) do
          allow(stats).to receive(:plugins_stats_report).and_raise(RuntimeError, "boom")
        end

        it "logs at warn with diagnostics and returns an empty map" do
          expect(stats.pipeline("main")).to eq({})
          expect(logger).to have_received(:warn).with("Failed to collect pipeline stats",
                                                      hash_including(:pipeline_id => "main",
                                                                     :exception => RuntimeError,
                                                                     :message => "boom"))
        end

        it "names the failing pipeline when collecting stats for all pipelines" do
          # pipeline iteration order is not guaranteed, so only fail for :main to make the
          # logged pipeline_id deterministic regardless of which pipeline is reported first
          allow(stats).to receive(:plugins_stats_report).and_return({})
          allow(stats).to receive(:plugins_stats_report).with(:main, anything, anything).and_raise(RuntimeError, "boom")

          expect(stats.pipeline).to eq({})
          expect(logger).to have_received(:warn).with("Failed to collect pipeline stats",
                                                      hash_including(:pipeline_id => :main,
                                                                     :exception => RuntimeError))
        end
      end
    end

    shared_examples "logs missing metrics at debug" do |method, message|
      it "logs at debug and returns an empty map" do
        expect(stats.send(method)).to eq({})
        expect(logger).to have_received(:debug).with(message, hash_including(:message => "not found"))
        expect(logger).not_to have_received(:warn)
      end
    end

    describe "#queue" do
      before(:each) { allow(stats.service).to receive(:get_shallow).with(:stats, :pipelines).and_raise(metric_not_found, "not found") }
      include_examples "logs missing metrics at debug", :queue, "Failed to collect queue stats, metrics not found"
    end

    describe "#events" do
      before(:each) { allow(stats).to receive(:extract_metrics).and_raise(metric_not_found, "not found") }
      include_examples "logs missing metrics at debug", :events, "Failed to collect events stats, metrics not found"
    end

    describe "#flow" do
      before(:each) { allow(stats).to receive(:extract_metrics).and_raise(metric_not_found, "not found") }
      include_examples "logs missing metrics at debug", :flow, "Failed to collect flow stats, metrics not found"
    end

    describe "#os" do
      before(:each) { allow(stats.service).to receive(:get_shallow).with(:os).and_raise(metric_not_found, "not found") }
      include_examples "logs missing metrics at debug", :os, "Failed to collect OS stats"
    end

    describe "#geoip" do
      before(:each) { allow(stats.service).to receive(:get_shallow).with(:geoip_download_manager).and_raise(metric_not_found, "not found") }
      include_examples "logs missing metrics at debug", :geoip, "Failed to collect geoip stats"
    end
  end
end
