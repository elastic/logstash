# Copyright Elasticsearch B.V. and/or licensed to Elasticsearch B.V. under one
# or more contributor license agreements. Licensed under the Elastic License;
# you may not use this file except in compliance with the Elastic License.

require "belzebuth"

# belzebuth calls Bundler.with_clean_env, which Bundler 4 removed
require "bundler"
module Bundler
  def self.with_clean_env(&block)
    with_unbundled_env(&block)
  end
end
require "yaml"
require "elasticsearch"
require "fileutils"
require "stud/try"
require "open3"
require "time"
require_relative "../../../../qa/integration/framework/cert_helpers"

VERSIONS_YML_PATH = File.join(File.dirname(__FILE__), "..", "..", "..", "..", "versions.yml")
VERSION_PATH = File.join(File.dirname(__FILE__), "..", "..", "..", "VERSION")
VERSION = File.exist?(VERSIONS_YML_PATH) ? YAML.load_file(VERSIONS_YML_PATH)['logstash'] : File.read(VERSION_PATH).strip

def get_logstash_path
  ENV["LOGSTASH_PATH"] || File.join(File.dirname(__FILE__), "../../../../")
end

def get_elasticsearch_path
  ENV["ELASTICSEARCH_PATH"] || File.join(File.dirname(__FILE__), "../../../../build/elasticsearch")
end

def elastic_password
  'elasticpass'
end

#
# Elasticsearch
#
def elasticsearch(options = {})
  temporary_path_data = Stud::Temporary.directory
  default_settings = {
    "path.data" => temporary_path_data,

    "xpack.monitoring.collection.enabled" => true,
    "xpack.security.enabled" => true,
    "action.destructive_requires_name" => false
  }
  settings = default_settings.merge(options.fetch(:settings, {}))
  settings_arguments = settings.collect { |k, v| "-E#{k}=#{v}" }

  unless bootstrap_password_exists?
    bootstrap_elastic_password
  end

  # Launch in the background and wait for /started/ stdout
  cmd = "bin/elasticsearch #{settings_arguments.join(' ')}"
  puts "Running elasticsearch: #{cmd}"
  response = Belzebuth.run(cmd, { :directory => get_elasticsearch_path, :wait_condition => /ClusterStateLicenseService.*license.*valid/, :timeout => 15 * 60 })
  unless response.successful?
    raise "Could not start Elasticsearch, response: #{response}"
  end

  begin
    start_es_xpack_trial
  rescue => e
    # if something goes wrong in connecting, stop the service and propagate the error, else it
    # could create many ES instances, one per failed tests, if this function is invoked in a test setup
    response.stop
    raise e
  end
  response
end

def start_es_xpack_trial
  if elasticsearch_client.perform_request(:get, '_license').body['license']['type'] != 'trial'
    resp = elasticsearch_client.perform_request(:post, '_license/start_trial', "acknowledge" => true)
    if resp.body["trial_was_started"] != true
      raise "Trial not started: #{resp.body}"
    end
  end
end

def bootstrap_elastic_password
  # we can't use Belzebuth here since the library doesn't support STDIN injection
  cmd = "bin/elasticsearch-keystore add bootstrap.password -f -x"
  result = Dir.chdir(get_elasticsearch_path) do |dir|
    _, status = Open3.capture2(cmd, :stdin_data => elastic_password)
    status
  end
  unless result.success?
    raise "Something went wrong when installing xpack,\ncmd: #{cmd}\nresponse: #{result}"
  end
end

def bootstrap_password_exists?
  cmd = "bin/elasticsearch-keystore list"
  response = Belzebuth.run(cmd, { :directory => get_elasticsearch_path })
  response.successful? && response.stdout_lines.any? { |line| line =~ /^bootstrap.password$/ }
end

def elasticsearch_xpack_installed?
  cmd = "bin/elasticsearch-plugin list"
  response = Belzebuth.run(cmd, { :directory => get_elasticsearch_path })
  response.stdout_lines.any? { |line| line =~ /x-pack/ }
end

def elasticsearch_client(options = { :url => "http://elastic:#{elastic_password}@localhost:9200" })
  Elasticsearch::Client.new(options)
end

def es_version
  response = elasticsearch_client.perform_request(:get, "")
  major, minor = response.body["version"]["number"].split(".")
  [major.to_i, minor.to_i]
end

def push_elasticsearch_config(pipeline_id, config, version = "1")
  major, minor = es_version
  if major >= 8 || (major == 7 && minor >= 10)
    elasticsearch_client.perform_request(:put, "_logstash/pipeline/#{pipeline_id}", {},
      { :pipeline => config, :username => "log.stash", :pipeline_metadata => {:version => version },
              :pipeline_settings => {"pipeline.batch.delay": "50"}, :last_modified => Time.now.utc.iso8601})
  else
    elasticsearch_client.index :index => '.logstash', :type => "_doc", id: pipeline_id, :body => { :pipeline => config }
  end
end

def cleanup_elasticsearch(index = MONITORING_INDEXES)
  elasticsearch_client.indices.delete :index => index
  elasticsearch_client.indices.refresh
end

def cleanup_system_indices(pipeline_ids)
  major, minor = es_version

  if major >= 8 || (major == 7 && minor >= 10)
    pipeline_ids.each do |id|
      begin
        elasticsearch_client.perform_request(:delete, "_logstash/pipeline/#{id}")
      rescue Elastic::Transport::Transport::Errors::NotFound => e
        puts ".logstash can be empty #{e.message}"
      end
    end
  else
    cleanup_elasticsearch(".logstash*")
  end

  elasticsearch_client.indices.refresh
end

def logstash_command_append(cmd, argument, value)
  if cmd !~ /#{Regexp.escape(argument)}/
    cmd << " #{argument} #{value}"
  else
    puts "Argument '#{argument}' already exist in the command: #{cmd}"
  end

  cmd
end

def logstash(cmd, options = {})
  logstash_with_empty_default(cmd, options, {"xpack.monitoring.enabled" => true})
end

def logstash_with_empty_default(cmd, options = {}, default_settings = {})
  temporary_settings = Stud::Temporary.directory
  temporary_data = Stud::Temporary.directory

  cmd = logstash_command_append(cmd, "--path.settings", temporary_settings)
  cmd = logstash_command_append(cmd, "--path.data", temporary_data)

  logstash_yaml = File.join(temporary_settings, "logstash.yml")
  IO.write(logstash_yaml, YAML::dump(default_settings.merge(options.fetch(:settings, {}))))
  FileUtils.cp(File.join(get_logstash_path, "config", "log4j2.properties"), File.join(temporary_settings, "log4j2.properties"))

  puts "Running logstash with #{cmd} in #{get_logstash_path} with settings #{options.inspect}"
  Belzebuth.run(cmd, {:directory => get_logstash_path }.merge(options.fetch(:belzebuth, { })))
end

def logstash_plugin(command, *args)
  cmd = Shellwords.join(["bin/logstash-plugin", command, *args])
  pwd = Pathname.new(get_logstash_path).cleanpath.to_s

  puts "Running logstash plugin manager with `#{cmd}` in `#{pwd}`"
  Belzebuth.run(cmd, directory: pwd, timeout: 60)
end

def verify_response!(cmd, response)
  unless response.successful?
    raise "Something went wrong when installing xpack,\ncmd: #{cmd}\nresponse: #{response}"
  end
end

# Starts Elasticsearch with HTTP/TLS enabled.
# Returns the Belzebuth process object.
def elasticsearch_with_tls(server_cert_pem, server_key_pem, ca_pem)
  es_config_dir = File.join(get_elasticsearch_path, "config")
  File.write(File.join(es_config_dir, "test-ca.crt"),     ca_pem)
  File.write(File.join(es_config_dir, "test-server.crt"), server_cert_pem)
  File.write(File.join(es_config_dir, "test-server.key"), server_key_pem)

  temporary_path_data = Stud::Temporary.directory
  settings = {
    "path.data"                                       => temporary_path_data,
    "discovery.type"                                  => "single-node",
    "xpack.monitoring.collection.enabled"             => true,
    "xpack.security.enabled"                          => true,
    "xpack.security.http.ssl.enabled"                 => true,
    "xpack.security.http.ssl.certificate"             => "test-server.crt",
    "xpack.security.http.ssl.key"                     => "test-server.key",
    "xpack.security.http.ssl.certificate_authorities" => "test-ca.crt",
    "action.destructive_requires_name"                => false
  }
  settings_args = settings.map { |k, v| "-E#{k}=#{v}" }

  bootstrap_elastic_password unless bootstrap_password_exists?

  cmd = "bin/elasticsearch #{settings_args.join(' ')}"
  puts "Running elasticsearch with TLS: #{cmd}"
  response = Belzebuth.run(cmd, {
    :directory     => get_elasticsearch_path,
    :wait_condition => /ClusterStateLicenseService.*license.*valid/,
    :timeout        => 15 * 60
  })
  raise "Could not start Elasticsearch with TLS: #{response}" unless response.successful?

  tls_client = elasticsearch_client_tls
  if tls_client.perform_request(:get, '_license').body['license']['type'] != 'trial'
    resp = tls_client.perform_request(:post, '_license/start_trial', "acknowledge" => true)
    raise "Trial not started: #{resp.body}" if resp.body["trial_was_started"] != true
  end

  response
end

# This ES client is only used for test. SSL verification is disabled.
def elasticsearch_client_tls
  Elasticsearch::Client.new(
    :url               => "https://elastic:#{elastic_password}@localhost:9200",
    :transport_options => { :ssl => { :verify => false } }
  )
end

def cleanup_tls_certs_from_es_config
  es_config_dir = File.join(get_elasticsearch_path, "config")
  %w[test-ca.crt test-server.crt test-server.key].each do |f|
    FileUtils.rm_f(File.join(es_config_dir, f))
  end
end
