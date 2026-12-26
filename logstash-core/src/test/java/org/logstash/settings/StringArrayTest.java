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

import org.junit.Test;

import java.util.List;
import java.util.Set;

import static org.junit.Assert.*;

public class StringArrayTest {
    @Test
    public void coercesDefaultsAndAssignments() {
        StringArray setting = new StringArray("testing", null);
        assertEquals(List.of(), setting.value());
        setting.set("foo");
        assertEquals(List.of("foo"), setting.value());
        setting.reset();
        assertFalse(setting.isSet());
        assertEquals(List.of(), setting.value());
    }

    @Test
    public void validatesStrictDefaultsAgainstOptions() {
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class,
                () -> new StringArray("testing", "bad", true, Set.of("foo")));
        assertEquals("Failed to validate the setting \"testing\" value(s): [\"bad\"]. Valid options are: [\"foo\"]",
                error.getMessage());
    }

    @Test
    public void nonStrictOnlyDefersDefaultValidation() {
        StringArray setting = new StringArray("testing", "raw", false, List.of("foo"));
        assertFalse(setting.isStrict());
        assertEquals("raw", setting.value());
        assertThrows(IllegalArgumentException.class, setting::validateValue);
        setting.set("foo");
        assertThrows(IllegalArgumentException.class, () -> setting.set(List.of("foo", 1)));
        assertThrows(IllegalArgumentException.class, () -> setting.set("bad"));
        assertEquals(List.of("foo"), setting.value());
    }
}
