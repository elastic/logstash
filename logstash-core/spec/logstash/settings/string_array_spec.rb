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

require 'spec_helper'
require 'set'
require 'logstash/settings'

describe LogStash::Setting::StringArray do
  let(:value) { [] }
  let(:strict) { true }
  let(:possible_strings) { nil }

  subject { described_class.new('testing', value, strict, possible_strings) }

  it 'uses the Java setting and preserves Ruby array coercion and reset' do
    setting = described_class.new('testing', nil)
    expect(setting.wrapped_setting).to be_a(Java::org.logstash.settings.StringArray)
    expect(setting.default).to eq([])
    expect(setting.set('foo')).to eq(['foo'])
    expect(setting.value).to be_a(Array)
    expect(setting).to be_set
    setting.reset
    expect(setting).not_to be_set
    expect(setting.value).to eq([])
  end

  it 'checks element types before a rejecting validator and conflicting options' do
    setting = described_class.new('testing', [], true, %w[allowed]) { |values| values.empty? }
    expect { setting.wrapped_setting.set(['foo', :bar, nil, 1]) }.to raise_error(
      Java::JavaLang::IllegalArgumentException,
      'Values of setting "testing" must be String. Received: [String, Symbol, NilClass, Integer]'
    )
  end

  it 'applies the Ruby validator before conflicting options in Java' do
    setting = described_class.new('testing', [], true, %w[foo]) { |values| values.empty? }
    message = 'Failed to validate setting "testing" with value: ["bad"]'
    expect { setting.wrapped_setting.set(['bad']) }.to raise_error(Java::JavaLang::IllegalArgumentException, message)
    expect { setting.set('bad') }.to raise_error(ArgumentError, message)
  end

  it 'validates strict defaults with Ruby Set membership and inspection' do
    options = Set.new(['foo'])
    invalid = ["a\nb", 'a"b', "a\nb"]
    default = ['foo', *invalid]
    message = "Failed to validate the setting \"testing\" value(s): #{invalid.inspect}. Valid options are: #{options.inspect}"
    expect { Java::org.logstash.settings.StringArray.new('testing', default, true, options) }
      .to raise_error(Java::JavaLang::IllegalArgumentException, message)
    expect { described_class.new('testing', default, true, options) }.to raise_error(ArgumentError, message)
  end

  it 'preserves a non-strict nil default and validates Java assignments before changing the value' do
    setting = described_class.new('testing', nil, false, %w[foo])
    expect(setting.value).to be_nil
    message = 'Setting "testing" must be a Array. Received:  (NilClass)'
    expect { setting.validate_value }.to raise_error(ArgumentError, message)
    expect { setting.wrapped_setting.validateValue }.to raise_error(Java::JavaLang::IllegalArgumentException, message)
    setting.set('foo')
    expect { setting.wrapped_setting.set(['bad']) }.to raise_error(
      Java::JavaLang::IllegalArgumentException,
      'Failed to validate the setting "testing" value(s): ["bad"]. Valid options are: ["foo"]'
    )
    expect(setting.value).to eq(%w[foo])
  end

  it 'uses Ruby any? to decide whether options restrict Java assignments' do
    options = Set.new([nil, false])
    setting = described_class.new('testing', [], true, options)
    setting.wrapped_setting.set(['foo'])
    expect(setting.value).to eq(%w[foo])
    options.add('bar')
    expect { setting.wrapped_setting.validateValue }.to raise_error(
      Java::JavaLang::IllegalArgumentException,
      "Failed to validate the setting \"testing\" value(s): [\"foo\"]. Valid options are: #{options.inspect}"
    )
  end

  context 'when given a coercible string' do
    context 'with 1 element' do
      let(:value) { %w[hello] }

      it 'returns 1 element' do
        expect(subject.value).to match(%w[hello])
      end
    end

    context 'with multiple elements' do
      let(:value) { %w[hello ninja] }

      it 'returns an array of strings' do
        expect(subject.value).to match(value)
      end
    end
  end

  context 'when defining possible_strings' do
    let(:possible_strings) { %w[foo bar] }
    let(:value) { %w[bar foo] }

    context 'when a single given value is not a possible_strings' do
      it 'should raise an ArgumentError' do
        expect { subject.set(%w[foo baz]) }.to raise_error(ArgumentError, "Failed to validate the setting \"#{subject.name}\" value(s): [\"baz\"]. Valid options are: #{possible_strings.inspect}")
      end
    end

    context 'when multiple given values are not a possible_strings' do
      it 'should raise an ArgumentError' do
        expect { subject.set(%w[foo baz boot]) }.to raise_error(ArgumentError, "Failed to validate the setting \"#{subject.name}\" value(s): [\"baz\", \"boot\"]. Valid options are: #{possible_strings.inspect}")
      end
    end
  end
end
