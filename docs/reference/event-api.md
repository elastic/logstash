---
mapped_pages:
  - https://www.elastic.co/guide/en/logstash/current/event-api.html
applies_to:
  stack: ga
  serverless: ga
---

# Event API [event-api]

This section is targeted for plugin developers and users of Logstash’s Ruby filter. Below we document recent changes (starting with version 5.0) in the way users have been accessing Logstash’s event based data in custom plugins and in the Ruby filter. Note that [Accessing event data and fields](/reference/event-dependent-configuration.md) data flow in Logstash’s config files — using [Field references](/reference/event-dependent-configuration.md#logstash-config-field-references) — is not affected by this change, and will continue to use existing syntax.


## Event Object [_event_object]

Event is the main object that encapsulates data flow internally in Logstash and provides an API for the plugin developers to interact with the event’s content. Typically, this API is used in plugins and in a Ruby filter to retrieve data and use it for transformations. Event object contains the original data sent to Logstash and any additional fields created during Logstash’s filter stages.

In 5.0, we’ve re-implemented the Event class and its supporting classes in pure Java. Since Event is a critical component in data processing,  a rewrite in Java improves performance and provides efficient serialization when storing data on disk. For the most part, this change aims at keeping backward compatibility and is transparent to the users. To this extent we’ve updated and published most of the plugins in Logstash’s ecosystem to adhere to the new API changes. However, if you are maintaining a custom plugin, or have a Ruby filter, this change will affect you. The aim of this guide is to describe the new API and provide examples to migrate to the new changes.


## Event API [_event_api]

Prior to version 5.0, developers could access and manipulate event data by directly using Ruby hash syntax. For example, `event[field] = foo`. While this is powerful, our goal is to abstract the internal implementation details and provide well-defined getter and setter APIs.

**Get API**

The getter is a read-only access of field-based data in an Event.

**Syntax:** `event.get(field)`

**Returns:** The field value, or `nil` if the field does not exist.

`field` can be a top-level field name or a nested [field reference](https://www.elastic.co/guide/en/logstash/current/field-references-deepdive.html) such as `[foo][bar]`.

For example, given an event with a string, a nested object, and metadata:

```ruby
event = LogStash::Event.new("message" => "hello", "foo" => {"bar" => [1, 2, 3]},
                            "@metadata" => {"source" => "web"})
event.get("message") # => "hello"
event.get("[message]") # => "hello"
event.get("[foo]") # => {"bar" => [1, 2, 3]}
event.get("[foo][bar]") # => [1, 2, 3]
event.get("[@metadata][source]") # => "web"
```

**Set API**

`event.set` updates the event in place.

**Syntax:** `event.set(field, value)`

**Returns:** The `value` argument if the call succeeds.

Call `set` separately on the event for each field. If you chain calls, the second `set` runs on the value returned by the first call.

```ruby
event = LogStash::Event.new
event.set("message", "hello") # => "hello"
event.set("[foo][bar]", 1) # => 1
event.set("[foo][baz]", 1.5) # => 1.5
event.set("[@metadata][source]", "web") # => "web"
```

Mutating a collection after setting it in the event has undefined behavior. To update a collection, set the nested field directly:

```ruby
event.set("[foo][bar]", {"a" => 1, "b" => 2, "c" => [1, 2]})
event.set("[foo][bar][c]", [3, 4]) # => [3, 4]
event.get("[foo][bar][c]") # => [3, 4]
```

Alternatively, pass a new collection to `set`:

```ruby
h = {"a" => 1, "b" => 2, "c" => [1, 2]}
event.set("[foo][bar]", h)
event.set("[foo][bar]", h.merge("c" => [3, 4]))
```


## Ruby Filter [_ruby_filter]

The [Ruby Filter](logstash-docs-md://lsr/plugins-filters-ruby.md) can be used to execute any ruby code and manipulate event data using the API described above. For example, using the new API:

```ruby
filter {
  ruby {
    code => 'event.set("lowercase_field", event.get("message").downcase)'
  }
}
```

For events with a string `message` field, this filter stores a lowercase copy in `lowercase_field`.
