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
require "json"
require "tmpdir"

describe "Logstash log format" do
  let(:settings) { LogStash::SETTINGS.clone }

  it "defaults to plain and accepts ECS alongside the existing formats" do
    expect(settings.get_default("log.format")).to eq("plain")
    %w[plain json ecs].each do |format|
      settings.set("log.format", format)
      expect(settings.get("log.format")).to eq(format)
    end
  end

  it "rejects unknown formats and lists ECS as an option" do
    expect { settings.get_setting("log.format").validate("xml") }
      .to raise_error(java.lang.IllegalArgumentException, /log.format: xml.*ecs/)
  end

  def with_configuration(path)
    Dir.mktmpdir do |dir|
      # Resolve the distribution's selectors locally without changing JVM properties.
      properties = File.read(File.expand_path("../../../#{path}", __dir__))
                       .gsub('${sys:ls.logs}', dir)
                       .gsub('${sys:ls.log.level}', 'info')
                       .gsub('${sys:ls.log.format}', 'ecs')
      context = org.apache.logging.log4j.core.LoggerContext.new("ecs-spec")
      stream = java.io.ByteArrayInputStream.new(properties.to_java_bytes)
      source = org.apache.logging.log4j.core.config.ConfigurationSource.new(stream)
      factory = org.logstash.log.LogstashConfigurationFactory.new
      config = factory.getConfiguration(context, source)
      begin
        config.start
        yield config
      ensure
        config.stop
        context.stop
      end
    end
  end

  let(:event) do
    context = java.util.HashMap.new
    context.put("pipeline.id", "orders")
    org.apache.logging.log4j.core.impl.Log4jLogEvent.newBuilder
      .setLoggerName("logstash.test")
      .setLevel(org.apache.logging.log4j.Level::ERROR)
      .setMessage(org.apache.logging.log4j.message.SimpleMessage.new("failed event"))
      .setContextMap(context)
      .setThrown(java.lang.IllegalStateException.new("bad input"))
      .build
  end

  def expect_ecs(logger, name)
    appender = logger.getAppenders.get(name)
    expect(appender).not_to be_nil
    line = String.from_java_bytes(appender.getLayout.toByteArray(event))
    expect(line.lines.size).to eq(1)
    expect(JSON.parse(line)).to include(
      "@timestamp" => a_kind_of(String), "ecs.version" => a_kind_of(String),
      "service.name" => "logstash", "log.level" => "ERROR", "log.logger" => "logstash.test",
      "message" => "failed event", "pipeline.id" => "orders",
      "error.type" => "java.lang.IllegalStateException", "error.message" => "bad input",
      "error.stack_trace" => a_string_including("IllegalStateException")
    )
  end

  %w[config/log4j2.properties docker/data/logstash/config/log4j2.file.properties].each do |path|
    it "formats console and rolling logs including slowlogs as ECS in #{path}" do
      with_configuration(path) do |config|
        %w[console rolling].each do |destination|
          expect_ecs(config.getRootLogger, "ecs_#{destination}")
          expect_ecs(config.getLoggerConfig("slowlog"), "ecs_#{destination}_slowlog")
        end
      end
    end
  end

  it "preserves pipeline exception details logged by the Ruby logger in the ECS message" do
    with_configuration("config/log4j2.properties") do |config|
      appender = config.getRootLogger.getAppenders.get("ecs_rolling")
      # Route only this logger to the temporary file, leaving the suite's root logger alone.
      name = "logstash.ecs.spec.#{object_id}"
      context = org.apache.logging.log4j.LogManager.getContext(false)
      active_config = context.getConfiguration
      route = org.apache.logging.log4j.core.config.LoggerConfig.new(name, org.apache.logging.log4j.Level::ERROR, false)
      route.addAppender(appender, nil, nil)
      active_config.addLogger(name, route)
      begin
        logger = LogStash::Logging::Logger.new(name)
        logger.error("Pipeline error", :exception => "ArgumentError", :error => "bad input",
                     :stacktrace => "pipeline.rb:10\npipeline.rb:20")
        lines = File.readlines(appender.getFileName)
        expect(lines.size).to eq(1)
        record = JSON.parse(lines.first)
        expect(record).to include("log.logger" => name, "log.level" => "ERROR", "service.name" => "logstash")
        expect(record.fetch("message")).to include(
          "Pipeline error", "ArgumentError", "bad input", "pipeline.rb:10", "pipeline.rb:20"
        )
      ensure
        active_config.removeLogger(name)
        context.updateLoggers
      end
    end
  end

  it "keeps Docker console-only by default" do
    with_configuration("docker/data/logstash/config/log4j2.properties") do |config|
      expect(config.getRootLogger.getAppenders.keySet.to_a).to eq(["ecs_console"])
      expect_ecs(config.getRootLogger, "ecs_console")
    end
  end
end
