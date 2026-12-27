# Copyright Elasticsearch B.V. and/or licensed to Elasticsearch B.V. under one
# or more contributor license agreements. Licensed under the Elastic License;
# you may not use this file except in compliance with the Elastic License.

require "spec_helper"
require "logstash/json"
require "logstash/runner"
require "config_management/elasticsearch_source"
require "config_management/extension"
require "license_checker/license_manager"
require "monitoring/monitoring"
require "stud/temporary"
require "logstash/ssl_file_tracker"

describe LogStash::ConfigManagement::ElasticsearchSource do
  let(:system_indices_api) { LogStash::ConfigManagement::SystemIndicesFetcher::SYSTEM_INDICES_API_PATH }
  let(:system_indices_url_search_regex) { Regexp.new("^#{Regexp.escape(system_indices_api)}[?]id=([^=&]+)$") }
  let(:system_indices_url_all_regex) { Regexp.new("^#{Regexp.escape(system_indices_api)}/?$") }
  let(:elasticsearch_url) { ["https://localhost:9898"] }
  let(:elasticsearch_username) { "elastictest" }
  let(:elasticsearch_password) { "testchangeme" }
  let(:extension) { LogStash::ConfigManagement::Extension.new }
  let(:system_settings) { LogStash::Runner::SYSTEM_SETTINGS.clone }
  let(:mock_license_client)  { double("http_client") }
  let(:license_status) { 'active'}
  let(:license_type) { 'trial' }
  let(:license_expiry_date) { Time.now + (60 * 60 * 24)}
  let(:license_expiry_in_millis) { license_expiry_date.to_i * 1000 }
  let(:license_reader) { LogStash::LicenseChecker::LicenseReader.new(system_settings, 'management') }
  let(:license_response) {
"{
  \"license\": {
    \"status\": \"#{license_status}\",
    \"uid\": \"9a48c67c-ce2c-4169-97bf-37d324b8ab80\",
    \"type\": \"#{license_type}\",
    \"issue_date\": \"2017-07-11T01:35:23.584Z\",
    \"issue_date_in_millis\": 1499736923584,
    \"expiry_date\": \"#{license_expiry_date.to_s}\",
    \"expiry_date_in_millis\": #{license_expiry_in_millis},
    \"max_nodes\": 1000,
    \"issued_to\": \"x-pack-elasticsearch_plugin_run\",
    \"issuer\": \"elasticsearch\",
    \"start_date_in_millis\": -1
  }
}"
  }

  let(:valid_xpack_response) {
    {
      "license" => {
        "status" => license_status,
        "uid" => "9a48c67c-ce2c-4169-97bf-37d324b8ab80",
        "type" => license_type,
        "expiry_date_in_millis" => license_expiry_in_millis
      },
      "features" => {
        "security" => {
          "description" => "Security for the Elastic Stack",
          "available" => true,
          "enabled" => true
        }
      }
    }
  }

  let(:no_xpack_response) {
    {"error" =>
       {"root_cause" =>
          [{"type" => "index_not_found_exception",
            "reason" => "no such index",
            "resource.type" => "index_or_alias",
            "resource.id" => "_xpack",
            "index_uuid" => "_na_",
            "index" => "_xpack"}],
        "type" => "index_not_found_exception",
        "reason" => "no such index",
        "resource.type" => "index_or_alias",
        "resource.id" => "_xpack",
        "index_uuid" => "_na_",
        "index" => "_xpack"},
     "status" => 404}
  }

  let(:settings) do
    {
      "xpack.management.enabled" => true,
      "xpack.management.pipeline.id" => "main",
      "xpack.management.elasticsearch.hosts" => elasticsearch_url,
      "xpack.management.elasticsearch.username" => elasticsearch_username,
      "xpack.management.elasticsearch.password" => elasticsearch_password,
    }
  end

  let(:es_version_response) { cluster_info("9.0.0") }
  let(:es_version_8_response) { cluster_info("8.0.0-SNAPSHOT") }
  let(:es_version_8_3_response) { cluster_info("8.3.0") }
  let(:elasticsearch_error_response) { {"error" => "Incorrect HTTP method for uri", "status" => 405} }

  before do
    extension.additionals_settings(system_settings)
    apply_settings(settings, system_settings)
  end

  subject { described_class.new(system_settings) }

  describe ".new" do
    before do
      allow_any_instance_of(described_class).to receive(:setup_license_checker)
      allow_any_instance_of(described_class).to receive(:license_check)
    end

    context "when password isn't set" do
      let(:settings) do
        {
          "xpack.management.enabled" => true,
          "xpack.management.pipeline.id" => "main",
          "xpack.management.elasticsearch.hosts" => elasticsearch_url,
          "xpack.management.elasticsearch.username" => elasticsearch_username,
          #"xpack.management.elasticsearch.password" => elasticsearch_password,
        }
      end

      it "should raise an ArgumentError" do
        expect { described_class.new(system_settings) }.to raise_error(ArgumentError)
      end
    end

    context "cloud settings" do
      let(:cloud_name) { 'abcdefghijklmnopqrstuvxyz' }
      let(:cloud_domain) { 'elastic.co' }
      let(:cloud_id) { "label:#{Base64.urlsafe_encode64("#{cloud_domain}$#{cloud_name}$ignored")}" }

      let(:settings) do
        {
            "xpack.management.enabled" => true,
            "xpack.management.pipeline.id" => "main",
            "xpack.management.elasticsearch.cloud_id" => cloud_id,
            "xpack.management.elasticsearch.cloud_auth" => "#{elasticsearch_username}:#{elasticsearch_password}"
        }
      end

      it "should not raise an ArgumentError" do
        expect { described_class.new(system_settings) }.not_to raise_error
      end

      context "when cloud_auth isn't set" do
        let(:settings) do
          {
              "xpack.management.enabled" => true,
              "xpack.management.pipeline.id" => "main",
              "xpack.management.elasticsearch.cloud_id" => cloud_id,
              #"xpack.management.elasticsearch.cloud_auth" => "#{elasticsearch_username}:#{elasticsearch_password}"
          }
        end

        it "will rely on username and password settings" do
          # since cloud_id and cloud_auth are simply containers for host and username/password
          # both could be set independently and if cloud_auth is not set then authn will be done
          # using the provided username/password settings, which can be set or not if not auth is
          # required.
          expect { described_class.new(system_settings) }.to_not raise_error
        end
      end

      context "when api_key is set (encoded or not)" do
        [
          { desc: "non-encoded", value: "foo:bar" },
          { desc: "encoded", value: Base64.strict_encode64("foo:bar") }
        ].each do |api_key_case|
          context "with #{api_key_case[:desc]} api_key" do
            let(:settings) do
              {
                "xpack.management.enabled" => true,
                "xpack.management.pipeline.id" => "main",
                "xpack.management.elasticsearch.api_key" => api_key_case[:value],
              }
            end

            it "will rely on #{api_key_case[:desc]} api_key for authentication" do
              # the http client used by xpack module is the same as the one used by the ES output plugin
              # and the HttpClientBuilder.setup_api_key method will handle both encoded and non-encoded api_key values.
              # These tests prevent future regressions if the plugin client is changed.
              expect { described_class.new(system_settings) }.to_not raise_error
            end
          end
        end
      end
    end

    context "valid settings" do
      let(:settings) do
        {
          "xpack.management.enabled" => true,
          "xpack.management.pipeline.id" => "main",
          "xpack.management.elasticsearch.hosts" => elasticsearch_url,
          "xpack.management.elasticsearch.username" => elasticsearch_username,
          "xpack.management.elasticsearch.password" => elasticsearch_password,
        }
      end

      # This spec is certainly indirect, and assumes that communication with Elasticsearch
      # will be done through an ES-output HttpClient available at described_class.client
      it 'creates an Elasticsearch HttpClient with product origin custom headers' do
        internal_client = subject.send(:client) # internal reach
        expect(internal_client)
          .to be_a_kind_of(LogStash::Outputs::ElasticSearch::HttpClient)
          .and(have_attributes(:client_settings => hash_including(:headers => hash_including("x-elastic-product-origin" => "logstash"))))
      end
    end
  end

  describe LogStash::ConfigManagement::SystemIndicesFetcher do
    subject { described_class.new }

    describe "system indices api" do
      let(:mock_client)  { double("http_client") }
      let(:config) { "input { generator { count => 100 } tcp { port => 6005 } } output { }}" }
      let(:es_version_8_2) { { major: 8, minor: 2} }
      let(:pipeline_id) { "super_generator" }
      let(:elasticsearch_response) { {"#{pipeline_id}" => {"pipeline" => "#{config}"}} }
      let(:all_pipelines) { JSON.parse(::File.read(::File.join(::File.dirname(__FILE__), "fixtures", "pipelines.json"))) }
      let(:mock_logger) { double("fetcher's logger").as_null_object }

      let(:bad_response_code_error) { LogStash::Outputs::ElasticSearch::HttpClient::Pool::BadResponseCodeError }

      before(:each) {
        allow(subject).to receive(:logger).and_return(mock_logger)
      }

      it "#fetch_config from ES v8.2" do
        expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(elasticsearch_response.clone)
        expect(subject.fetch_config(es_version_8_2, [pipeline_id], mock_client)).to eq(elasticsearch_response)
        expect(subject.get_single_pipeline_setting(pipeline_id)).to eq({"pipeline" => "#{config}"})
      end

      {
        'v8.3' => { major: 8, minor: 3},
        'v9.0' => { major: 9, minor: 0}
      }.each do |desc, es_version|
        context "ES #{desc}" do
          it "#fetch_config works" do
            expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}?id=#{pipeline_id}").and_return(elasticsearch_response.clone)
            expect(subject.fetch_config(es_version, [pipeline_id], mock_client)).to eq(elasticsearch_response)
            expect(subject.get_single_pipeline_setting(pipeline_id)).to eq({"pipeline" => "#{config}"})
          end

          it "returns no pipelines when the fallback finds no matches" do
            wildcard_search_path = "#{described_class::SYSTEM_INDICES_API_PATH}?id=#{pipeline_id}"
            expect(mock_client).to receive(:get).with(wildcard_search_path)
                                                .and_raise(bad_response_code_error.new(404, wildcard_search_path, nil, '{}'))
            expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return({})
            expect(subject.fetch_config(es_version, [pipeline_id], mock_client)).to eq({})
          end

          it "raises when both requests return 404" do
            # 404's on Wildcard search need to be confirmed with a 404 from the get-all endpoint
            wildcard_search_path = "#{described_class::SYSTEM_INDICES_API_PATH}?id=#{pipeline_id}"
            expect(mock_client).to receive(:get).with(wildcard_search_path)
                                                .and_raise(bad_response_code_error.new(404, wildcard_search_path, nil, '{}'))
            get_all_path = "#{described_class::SYSTEM_INDICES_API_PATH}/"
            expect(mock_client).to receive(:get).with(get_all_path)
                                                .and_raise(bad_response_code_error.new(404, get_all_path, nil, '{}'))
            expect { subject.fetch_config(es_version, [pipeline_id], mock_client) }.to raise_error(LogStash::ConfigManagement::ElasticsearchSource::RemoteConfigError)
          end
        end
      end

      it "#fetch_config should raise error" do
        expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(elasticsearch_error_response.clone)
        expect { subject.fetch_config(es_version_8_2, ["apache", "nginx"], mock_client) }.to raise_error(LogStash::ConfigManagement::ElasticsearchSource::RemoteConfigError)
      end

      describe "wildcard" do
        it "should accept * " do
          expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(all_pipelines.clone)
          expect(mock_logger).to receive(:warn).never
          expect(subject.fetch_config(es_version_8_2, ["*"], mock_client).keys.length).to eq(all_pipelines.keys.length)
        end

        it "should accept multiple * in one pattern " do
          expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(all_pipelines.clone)
          expect(mock_logger).to receive(:warn).never
          expect(subject.fetch_config(es_version_8_2, ["host*_pipeline*"], mock_client).keys).to eq(["host1_pipeline1", "host1_pipeline2", "host2_pipeline1", "host2_pipeline2"])
        end

        it "should give unique pipeline with multiple wildcard patterns" do
          expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(all_pipelines.clone)
          expect(subject).to receive(:log_pipeline_not_found).with(["*pipeline*"]).exactly(1)
          expect(subject.fetch_config(es_version_8_2, ["host1_pipeline*", "host2_pipeline*", "*pipeline*"], mock_client).keys).to eq(["host1_pipeline1", "host1_pipeline2", "host2_pipeline1", "host2_pipeline2"])
        end

        it "should accept a mix of wildcard and non wildcard pattern" do
          expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(all_pipelines.clone)
          expect(mock_logger).to receive(:warn).never
          expect(subject.fetch_config(es_version_8_2, ["host1_pipeline*", "host2_pipeline*", "super_generator"], mock_client).keys).to eq(["super_generator", "host1_pipeline1", "host1_pipeline2", "host2_pipeline1", "host2_pipeline2"])
        end

        it "should log unmatched pattern" do
          pipeline_ids = ["very_awesome_pipeline", "*whatever*"]
          expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(all_pipelines.clone)
          expect(subject).to receive(:log_pipeline_not_found).with(pipeline_ids).exactly(1)
          expect(subject.fetch_config(es_version_8_2, pipeline_ids, mock_client)).to eq({})
        end

        it "should log unmatched pattern and return matched pipeline" do
          pipeline_ids = ["very_awesome_pipeline", "*whatever*"]
          expect(mock_client).to receive(:get).with("#{described_class::SYSTEM_INDICES_API_PATH}/").and_return(all_pipelines.clone)
          expect(subject).to receive(:log_pipeline_not_found).with(pipeline_ids).exactly(1)
          expect(subject.fetch_config(es_version_8_2, pipeline_ids + [pipeline_id], mock_client)).to eq(elasticsearch_response)
        end
      end
    end
  end

  describe "#match?" do
    subject { described_class.new(system_settings) }
    # we are testing the arguments here, not the license checker
    before do
      allow_any_instance_of(described_class).to receive(:setup_license_checker)
      allow_any_instance_of(described_class).to receive(:license_check)
    end

    context "when enabled" do
      let(:settings) do
        {
          "xpack.management.enabled" => true,
          "xpack.management.elasticsearch.username" => "testuser",
          "xpack.management.elasticsearch.password" => "testpassword"
        }
      end

      it "returns true" do
        expect(subject.match?).to be_truthy
      end
    end

    context "when disabled" do
      let(:settings) { {"xpack.management.enabled" => false} }

      it "returns false" do
        expect(subject.match?).to be_falsey
      end
    end
  end

  describe "#pipeline_configs" do
    let(:pipeline_id) { "apache" }
    let(:mock_client)  { double("http_client") }
    let(:settings) { super().merge({ "xpack.management.pipeline.id" => pipeline_id }) }
    let(:config) { "input { generator {} } filter { mutate {} } output { }" }
    let(:username) { 'log.stash' }
    let(:pipeline_settings) do
      {
        "pipeline.batch.delay"       => "50",
        "pipeline.workers"           => "99",
        "pipeline.ordered"           => "false",
        "pipeline.ecs_compatibility" => "v1",

        # invalid settings to be ignored...
        "pipeline.output.workers"    => "99",
        "nonsensical.invalid.setting" => "-9999",
      }
    end
    let(:pipeline_metadata) do
      {
        "version" => 5,
        "type" => "logstash_pipeline",
      }
    end
    let(:pipelines) { { pipeline_id => config } }
    let(:elasticsearch_response) do
      pipelines.transform_values do |pipeline_config|
        {
          "username" => username,
          "modified_timestamp" => "2017-02-28T23:02:17.023Z",
          "pipeline_metadata" => pipeline_metadata,
          "pipeline" => pipeline_config,
          "pipeline_settings" => pipeline_settings,
        }
      end
    end

    before do
      allow(mock_client).to receive(:get).with("/").and_return(es_version_response)
      allow(mock_license_client).to receive(:get).with('_xpack').and_return(valid_xpack_response)
      allow(mock_license_client).to receive(:get).with('/').and_return(cluster_info(LOGSTASH_VERSION))

      allow_any_instance_of(LogStash::LicenseChecker::LicenseReader).to receive(:client).and_return(mock_license_client)
    end

    { "9.0.0" => :search, "8.0.0" => :all }.each do |es_version, strategy|
      context "with Elasticsearch #{es_version}" do
        let(:es_version_response) { cluster_info(es_version) }

        before do
          endpoint = strategy == :search ? system_indices_url_search_regex : system_indices_url_all_regex
          allow(mock_client).to receive(:get).with(endpoint).and_return(elasticsearch_response)
        end

        context "with one `pipeline_id` configured" do
          context "when successfully fetching a remote configuration" do
            let(:logger_stub) { double("Logger").as_null_object }
            before :each do
              expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
              allow_any_instance_of(described_class).to receive(:logger).and_return(logger_stub)
            end

            it "returns a valid pipeline config" do
              pipeline_config = subject.pipeline_configs

              expect(pipeline_config.first.config_string).to match(config)
              expect(pipeline_config.first.pipeline_id.to_sym).to eq(pipeline_id.to_sym)
            end

            it "applies allowed settings and logs warning about ignored settings" do
              pipeline_config = subject.pipeline_configs
              pipeline_settings = pipeline_config[0].settings

              aggregate_failures do
                # explicitly given settings
                expect(pipeline_settings.get_setting("pipeline.workers")).to be_set.and(have_attributes(value: 99))
                expect(pipeline_settings.get_setting("pipeline.batch.delay")).to be_set.and(have_attributes(value: 50))
                expect(pipeline_settings.get_setting("pipeline.ordered")).to be_set.and(have_attributes(value: "false"))
                expect(pipeline_settings.get_setting("pipeline.ecs_compatibility")).to be_set.and(have_attributes(value: "v1"))

                # valid non-provided settings
                expect(pipeline_settings.get_setting("queue.type")).to_not be_set

                # invalid provided settings
                %w(
                  pipeline.output.workers
                  nonsensical.invalid.setting
                ).each do |invalid_setting|
                  expect(pipeline_settings.registered?(invalid_setting)).to be false
                  expect(logger_stub).to have_received(:warn).with(/Ignoring .+ '#{Regexp.quote(invalid_setting)}'/)
                end
              end
            end
          end

          context "when the license has expired" do
            let(:license_status) { 'expired'}
            let(:license_expiry_date) { Time.now - (60 * 60 * 24)}

            before :each do
              expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
            end

            it "returns a valid pipeline config" do
              pipeline_config = subject.pipeline_configs

              expect(pipeline_config.first.config_string).to match(config)
              expect(pipeline_config.first.pipeline_id.to_sym).to eq(pipeline_id.to_sym)
            end
          end

          context "when the license server is not available" do
            before :each do
              allow(mock_license_client).to receive(:get).with('_xpack').and_raise("An error is here")
              allow_any_instance_of(LogStash::LicenseChecker::LicenseReader).to receive(:build_client).and_return(mock_license_client)
            end

            it 'should raise an error' do
              expect {subject.pipeline_configs}.to raise_error(LogStash::LicenseChecker::LicenseError)
            end
          end

          context "when the xpack is not installed" do
            before :each do
              expect(mock_license_client).to receive(:get).with('_xpack').and_return(no_xpack_response)
              allow_any_instance_of(LogStash::LicenseChecker::LicenseReader).to receive(:build_client).and_return(mock_license_client)
            end

            it 'should raise an error' do
              expect {subject.pipeline_configs}.to raise_error(LogStash::LicenseChecker::LicenseError)
            end
          end

          context "when ES is serverless" do
            before do
              expect(mock_license_client).to receive(:get).with('/').and_return(cluster_info(LOGSTASH_VERSION, 'serverless'))
            end

            it "passes license check" do
              expect(subject.license_check).to be_truthy
            end
          end

          describe "security enabled/disabled in Elasticsearch" do
            let(:xpack_response) do
              {
                  "license" => {
                      "status" => license_status,
                      "uid" => "9a48c67c-ce2c-4169-97bf-37d324b8ab80",
                      "type" => license_type,
                      "expiry_date_in_millis" => license_expiry_in_millis
                  },
                  "features" => {
                      "security" => {
                          "description" => "Security for the Elastic Stack",
                          "available" => true,
                          "enabled" => security_enabled
                      }
                  }
              }
            end

            before :each do
              allow(mock_license_client).to receive(:get).with('_xpack').and_return(xpack_response)
              allow_any_instance_of(LogStash::LicenseChecker::LicenseReader).to receive(:build_client).and_return(mock_license_client)
            end

            context "when security is disabled in Elasticsearch" do
              let(:security_enabled) { false }
              it 'should raise an error' do
                expect { subject.pipeline_configs }.to raise_error(LogStash::LicenseChecker::LicenseError)
              end
            end

            context "when security is enabled in Elasticsearch" do
              let(:security_enabled) { true }
              it 'should not raise an error' do
                expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
                expect { subject.pipeline_configs }.not_to raise_error
              end
            end
          end

          context "With an invalid basic license, it should raise an error" do
            let(:license_type) { 'basic' }

            it 'should raise an error' do
              expect {subject.pipeline_configs}.to raise_error(LogStash::LicenseChecker::LicenseError)
            end
          end

          # config management can be used with any license type except basic
          (::LogStash::LicenseChecker::LICENSE_TYPES - ["basic"]).each do |license_type|
            context "With a valid #{license_type} license, it should return a pipeline " do
              before do
                expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
              end

              let(:license_type) { license_type }

              it "returns a valid pipeline config" do
                pipeline_config = subject.pipeline_configs

                expect(pipeline_config.first.config_string).to match(config)
                expect(pipeline_config.first.pipeline_id.to_sym).to eq(pipeline_id.to_sym)
              end
            end
          end
        end

        context "with multiple pipeline IDs configured" do
          before do
            expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
          end

          context "when successfully fetching multiple remote configurations" do
            let(:pipelines) do
              {
                  "apache" => config_apache,
                  "firewall" => config_firewall
              }
            end
            let(:pipeline_id) { pipelines.keys }

            let(:config_apache) { "input { generator { id => '123'} } filter { mutate {} } output { }" }
            let(:config_firewall) { "input { generator { id => '321' } } filter { mutate {} } output { }" }

            it "returns a valid pipeline config" do
              pipeline_config = subject.pipeline_configs

              expect(pipeline_config.collect(&:config_string)).to include(*pipelines.values)
              expect(pipeline_config.map(&:pipeline_id).collect(&:to_sym)).to include(*pipelines.keys.collect(&:to_sym))
            end
          end
        end

        context "when the configuration is not found" do
          let(:elasticsearch_response) { {} }

          before do
            expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
          end

          it "returns no pipeline config" do
            expect(subject.pipeline_configs).to be_empty
          end
        end

        context "when any error returned from elasticsearch" do
          let(:elasticsearch_response) { elasticsearch_error_response }

          before do
            expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
          end

          it "raises a `RemoteConfigError`" do
            expect { subject.pipeline_configs }.to raise_error LogStash::ConfigManagement::ElasticsearchSource::RemoteConfigError
          end
        end
      end
    end

    describe "when fetching pipelines fails" do
      let(:bad_response_404) { LogStash::Outputs::ElasticSearch::HttpClient::Pool::BadResponseCodeError.new(404, "url", "request_body", "response_body") }

      before do
        expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
      end

      it "propagates unexpected errors from Elasticsearch 9" do
        expect(mock_client).to receive(:get).with(system_indices_url_search_regex).and_raise("Something bad")
        expect { subject.pipeline_configs }.to raise_error /Something bad/
      end

      context "8.0" do
        let(:es_version_response) { es_version_8_response }

        it "raises when the get-all request returns 404" do
          expect(mock_client).to receive(:get).with(system_indices_url_all_regex).and_raise(bad_response_404)
          expect { subject.pipeline_configs }.to raise_error /response code '404'/
        end
      end

      context "8.3+" do
        it "returns empty pipeline when ES search 404's but client-side 200's and includes no matching pipelines" do
          expect(mock_client).to receive(:get).with("/").and_return(es_version_8_3_response)
          expect(mock_client).to receive(:get).with(system_indices_url_search_regex).and_raise(bad_response_404)
          expect(mock_client).to receive(:get).with(system_indices_url_all_regex).and_return({})
          expect(subject.pipeline_configs).to be_empty
        end

        it "raises the 404 when ES search 404's and client-side query 404's too" do
          expect(mock_client).to receive(:get).with("/").and_return(es_version_8_3_response)
          expect(mock_client).to receive(:get).with(system_indices_url_search_regex).and_raise(bad_response_404)
          expect(mock_client).to receive(:get).with(system_indices_url_all_regex).and_raise(bad_response_404)
          expect { subject.pipeline_configs }.to raise_error /response code '404'/
        end
      end
    end
  end

  describe "#get_es_version" do
    let(:mock_client)  { double("http_client") }

    before do
      expect_any_instance_of(described_class).to receive(:build_client).and_return(mock_client)
      allow(mock_license_client).to receive(:get).with('/').and_return(cluster_info(LOGSTASH_VERSION))
      allow(mock_license_client).to receive(:get).with('_xpack').and_return(valid_xpack_response)
      allow_any_instance_of(LogStash::LicenseChecker::LicenseReader).to receive(:client).and_return(mock_license_client)
    end

    it "parses an Elasticsearch 9 snapshot version" do
      expected_version = { major: 9, minor: 0 }
      allow(mock_client).to receive(:get).with("/").and_return(cluster_info("9.0.0-SNAPSHOT"))
      expect(subject.get_es_version).to eq expected_version
    end

    it "parses an Elasticsearch 8 snapshot version" do
      expected_version = { major: 8, minor: 0 }
      allow(mock_client).to receive(:get).with("/").and_return(es_version_8_response)
      expect(subject.get_es_version).to eq expected_version
    end

    it "responses with an error" do
      allow(mock_client).to receive(:get).with("/").and_return(elasticsearch_error_response)
      expect { subject.get_es_version }.to raise_error(LogStash::ConfigManagement::ElasticsearchSource::RemoteConfigError)
    end
  end

  describe "ssl_file_tracker injection" do
    let(:tracker) { instance_double(LogStash::SslFileTracker) }
    let(:license_manager) { instance_double(LogStash::LicenseChecker::LicenseManager).as_null_object }

    before do
      allow_any_instance_of(described_class).to receive(:setup_license_checker).and_return(license_manager)
      allow_any_instance_of(described_class).to receive(:license_check)
      allow(tracker).to receive(:register_paths)
      allow(tracker).to receive(:consume_stale).and_return(false)
    end

    it "registers both CPM and CPM-license paths with the tracker" do
      described_class.new(system_settings, tracker)
      expect(tracker).to have_received(:register_paths).with(described_class::SSL_TRACK_ID_CPM, anything)
      expect(tracker).to have_received(:register_paths).with(described_class::SSL_TRACK_ID_LICENSE, anything)
    end

    it "invalidates the CPM client when the tracker reports stale during pipeline_configs" do
      allow(tracker).to receive(:consume_stale).with(described_class::SSL_TRACK_ID_CPM).and_yield
      instance = described_class.new(system_settings, tracker)
      allow(instance).to receive(:license_check)
      allow(instance).to receive(:get_es_version).and_return(major: 9, minor: 0)

      old_client = double("old_client")
      expect(old_client).to receive(:close)
      instance.instance_variable_get(:@es_client_holder).instance_variable_set(:@client, old_client)
      allow(instance).to receive(:build_client).and_return(double("new_client", get: {}))

      instance.pipeline_configs
    end

    it "does not invalidate the client when the tracker reports not stale" do
      instance = described_class.new(system_settings, tracker)
      allow(instance).to receive(:license_check)
      allow(instance).to receive(:get_es_version).and_return(major: 9, minor: 0)

      old_client = double("old_client", get: {})
      expect(old_client).not_to receive(:close)
      instance.instance_variable_get(:@es_client_holder).instance_variable_set(:@client, old_client)

      instance.pipeline_configs
    end

    it "threads the tracker and CPM license id into setup_license_checker" do
      expect_any_instance_of(described_class).to receive(:setup_license_checker).with(
        described_class::FEATURE_INTERNAL,
        ssl_file_tracker: tracker,
        tracking_id: described_class::SSL_TRACK_ID_LICENSE
      ).and_return(license_manager)
      described_class.new(system_settings, tracker)
    end
  end
end
