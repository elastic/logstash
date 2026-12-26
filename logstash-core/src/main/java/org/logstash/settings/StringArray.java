/*
 * Licensed to Elasticsearch B.V. under one or more contributor
 * license agreements. See the NOTICE file distributed with
 * this work for additional information regarding copyright
 * ownership. Elasticsearch B.V. licenses this file to you under
 * the Apache License, Version 2.0 (the "License"); you may
 * not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *	http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing,
 * software distributed under the License is distributed on an
 * "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
 * KIND, either express or implied.  See the License for the
 * specific language governing permissions and limitations
 * under the License.
 */
package org.logstash.settings;

import org.jruby.RubyArray;
import org.jruby.RubyString;
import org.jruby.javasupport.JavaUtil;
import org.jruby.runtime.builtin.IRubyObject;

import java.util.ArrayList;
import java.util.Collection;
import java.util.Collections;
import java.util.List;
import java.util.function.Predicate;
import java.util.stream.Collectors;
import java.util.stream.IntStream;

public final class StringArray extends BaseSetting<Object> {
    private final Object possibleStrings;
    private final Predicate<List<?>> validator;

    public StringArray(String name, Object defaultValue) {
        this(name, defaultValue, true);
    }

    public StringArray(String name, Object defaultValue, boolean strict) {
        this(name, defaultValue, strict, null);
    }

    public StringArray(String name, Object defaultValue, boolean strict, Object possibleStrings) {
        this(name, defaultValue, strict, possibleStrings, noValidator());
    }

    public StringArray(String name, Object defaultValue, boolean strict, Object possibleStrings,
                       Predicate<List<?>> validator) {
        super(name, strict, noValidator());
        if (possibleStrings != null && !(possibleStrings instanceof IRubyObject)
                && !(possibleStrings instanceof Collection<?>)) {
            throw new IllegalArgumentException("Expected a collection of possible strings");
        }
        this.possibleStrings = possibleStrings;
        this.validator = validator;
        this.defaultValue = strict ? coerce(defaultValue) : defaultValue;
        if (strict) {
            validate(this.defaultValue);
        }
    }

    public List<?> coerce(Object value) {
        if (value == null) {
            return List.of();
        }
        return value instanceof List<?> list ? list : Collections.singletonList(value);
    }

    @Override
    public void setSafely(Object value) {
        List<?> values = coerce(value);
        // BaseSetting validates only strict assignments. Array assignments always validate.
        if (!isStrict()) {
            validate(values);
        }
        super.setSafely(values);
    }

    @Override
    public void validate(Object input) {
        if (!(input instanceof List<?> values)) {
            throw new IllegalArgumentException("Setting \"" + getName() + "\" must be a Array. Received: "
                    + (input == null ? "" : input) + " (" + typeName(input) + ")");
        }
        if (!allStrings(values)) {
            throw new IllegalArgumentException("Values of setting \"" + getName()
                    + "\" must be String. Received: " + types(values));
        }
        if (!validator.test(values)) {
            throw new IllegalArgumentException("Failed to validate setting \"" + getName()
                    + "\" with value: " + inspect(values));
        }
        if (!hasOptions()) {
            return;
        }
        List<String> invalid = new ArrayList<>();
        for (int i = 0; i < values.size(); i++) {
            if (!isAllowed(values, i)) {
                invalid.add(inspectElement(values, i));
            }
        }
        if (!invalid.isEmpty()) {
            throw new IllegalArgumentException("Failed to validate the setting \"" + getName()
                    + "\" value(s): " + invalid + ". Valid options are: " + inspect(possibleStrings));
        }
    }

    // Keep Ruby collections intact so membership and error messages use their own semantics.
    private boolean hasOptions() {
        if (possibleStrings instanceof IRubyObject options) {
            return options.callMethod(options.getRuntime().getCurrentContext(), "any?").isTrue();
        }
        return possibleStrings instanceof Collection<?> options && !options.isEmpty();
    }

    private boolean isAllowed(List<?> values, int index) {
        if (possibleStrings instanceof IRubyObject options) {
            IRubyObject value = values instanceof RubyArray<?> array ? array.entry(index)
                    : JavaUtil.convertJavaToRuby(options.getRuntime(), values.get(index));
            return options.callMethod(options.getRuntime().getCurrentContext(), "include?", value).isTrue();
        }
        return ((Collection<?>) possibleStrings).contains(values.get(index));
    }

    private static boolean allStrings(List<?> values) {
        if (values instanceof RubyArray<?> array) {
            // List access converts Ruby elements to Java, losing their original Ruby types.
            for (int i = 0; i < array.size(); i++) {
                if (!(array.entry(i) instanceof RubyString)) {
                    return false;
                }
            }
            return true;
        }
        return values.stream().allMatch(String.class::isInstance);
    }

    private static String types(List<?> values) {
        if (values instanceof RubyArray<?> array) {
            return IntStream.range(0, array.size())
                    .mapToObj(i -> array.entry(i).getMetaClass().getRealClass().getName(array.getRuntime().getCurrentContext()))
                    .collect(Collectors.joining(", ", "[", "]"));
        }
        return values.stream().map(StringArray::typeName).toList().toString();
    }

    private static String typeName(Object value) {
        return value == null ? "NilClass" : value.getClass().getSimpleName();
    }

    private static String inspect(Object values) {
        if (values instanceof IRubyObject ruby) {
            return ruby.callMethod(ruby.getRuntime().getCurrentContext(), "inspect").asJavaString();
        }
        return ((Collection<?>) values).stream().map(StringArray::quote).toList().toString();
    }

    private static String inspectElement(List<?> values, int index) {
        if (values instanceof RubyArray<?> array) {
            return array.entry(index).callMethod(array.getRuntime().getCurrentContext(), "inspect").asJavaString();
        }
        return quote(values.get(index));
    }

    private static String quote(Object element) {
        String value = String.valueOf(element);
        return "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
    }
}
