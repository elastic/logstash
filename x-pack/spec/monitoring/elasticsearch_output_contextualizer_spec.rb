# Copyright Elasticsearch B.V. and/or licensed to Elasticsearch B.V. under one
# or more contributor license agreements. Licensed under the Elastic License;
# you may not use this file except in compliance with the Elastic License.

require "spec_helper"
require "monitoring/outputs/elasticsearch_monitoring"

describe LogStash::MonitoringExtension do
  describe ".prepare_elasticsearch_output_class!" do
    let(:output_class) { LogStash::Outputs::ElasticSearch }
    let(:contextualizer) { LogStash::Plugins::Contextualizer }

    it "prepares the parent output without instantiating it" do
      expect(output_class).not_to receive(:new)

      described_class.prepare_elasticsearch_output_class!

      expect(output_class.ancestors).to include(contextualizer)
    end

    it "is idempotent" do
      described_class.prepare_elasticsearch_output_class!
      described_class.prepare_elasticsearch_output_class!

      expect(output_class.ancestors.count { |ancestor| ancestor.equal?(contextualizer) }).to eq(1)
    end
  end
end
