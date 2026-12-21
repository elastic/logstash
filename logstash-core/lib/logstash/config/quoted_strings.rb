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

module LogStashConfig
  module QuotedStrings
    def parse(input, options = {})
      # A quote after two backslashes can be part of an existing value, even
      # when treating it as a closing quote would also produce a valid config.
      tree = super
      return tree if tree || @pair_backslashes
      return unless (options[:root] || root) == :config && options[:index].to_i.zero?
      return unless options.fetch(:consume_all_input, consume_all_input?) && input.match?(/\\\\["']/)

      # A fresh parser has its own Treetop cache and leaves the original
      # error location intact if the second interpretation also fails.
      fallback = self.class.new
      fallback.pair_backslashes = true
      tree = fallback.parse(input, options)
      self.index = fallback.index if tree
      tree
    end

    protected

    attr_writer :pair_backslashes
  end
end
