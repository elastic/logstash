require 'json'
require_relative '../spec_helper'
require_relative '../../shared_examples/container_config'
require_relative '../../shared_examples/container_options'
require_relative '../../shared_examples/container'
require_relative '../../shared_examples/xpack'

describe 'A container running the minimal image' do
  it_behaves_like 'the container is configured correctly', 'minimal'
  it_behaves_like 'it runs with different configurations', 'minimal'
  it_behaves_like 'it applies settings correctly', 'minimal'
  it_behaves_like 'a container with xpack features', 'minimal'

  context 'The running container' do
    before do
      @image = find_image('minimal')
      @container = start_container(@image, {})
    end

    after do
      cleanup_container(@container)
    end

    it 'should be based on Red Hat Enterprise Linux' do
      expect(exec_in_container(@container, 'cat /etc/redhat-release')).to match /Red Hat Enterprise Linux/
    end

    it 'should have the minimal plugins installed' do
      metadata = JSON.parse(File.read(File.join(ROOT, 'rakelib', 'plugins-metadata.json')))
      minimal_plugins = metadata.select { |_, plugin| plugin['minimal-plugins'] }.keys
      installed = exec_in_container(@container, 'bin/logstash-plugin list').lines.map(&:strip)

      expect(installed).to include(*minimal_plugins)
      expect(installed).not_to include('logstash-integration-kafka', 'logstash-integration-jdbc', 'logstash-filter-geoip', 'logstash-input-file')
    end
  end

  context 'when adding plugins with --gemfile' do
    before do
      @image = find_image('minimal')
      @container = start_container(@image, {})
    end

    after do
      cleanup_container(@container)
    end

    it 'installs the listed plugins and runs a pipeline that uses them' do
      gemfile = %q(gem "logstash-filter-translate")
      write = @container.exec(['bash', '-c', "echo '#{gemfile}' > /tmp/plugins.rb"])
      expect(write[2]).to eq(0)

      install = @container.exec(['bin/logstash-plugin', 'install', '--gemfile', '/tmp/plugins.rb'])
      expect(install[2]).to eq(0), install[0].join + install[1].join
      expect(install[0].join).to match /Installation successful/

      # translate loads rufus-scheduler, which needs timezone data from the tzinfo-data gem
      config = %q(input { generator { count => 1 } } filter { translate { source => "message" target => "t" dictionary => { "a" => "b" } } } output { stdout {} })
      check = @container.exec(['bin/logstash', '--path.data', '/tmp/config-test', '--config.test_and_exit', '-e', config])
      expect(check[2]).to eq(0), check[0].join + check[1].join
    end
  end
end
