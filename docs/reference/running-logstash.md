---
mapped_pages:
  - https://www.elastic.co/guide/en/logstash/current/running-logstash.html
applies_to:
  stack: ga
  serverless: ga
---

# Running Logstash as a Service on Debian or RPM [running-logstash]

Logstash is not started automatically after installation. Starting and stopping Logstash depends on the init system of the underlying operating system, which is now systemd.

As systemd is now the de-facto init system, here are some common operating systems and versions that use it.  This list is intended to be informative, not exhaustive.

| Distribution | Service System |
| --- | --- |
| Ubuntu 16.04 and newer | [systemd](#running-logstash-systemd) |
| Debian 8 "jessie" and newer | [systemd](#running-logstash-systemd) |
| CentOS (and RHEL) 7 and newer | [systemd](#running-logstash-systemd) |

## Running Logstash by Using Systemd [running-logstash-systemd]

Distributions like Debian Jessie, Ubuntu 15.10+, and many of the SUSE derivatives use systemd and the `systemctl` command to start and stop services. The Debian and RPM packages install the unit file at `/lib/systemd/system/logstash.service`.

Before starting the service, configure a pipeline.
The packaged `/etc/logstash/pipelines.yml` loads all files matching `/etc/logstash/conf.d/*.conf` into the `main` pipeline.
If you already have a pipeline, skip the example and start the service with `sudo systemctl start logstash.service`.

### Try a First Pipeline [running-logstash-first-pipeline]

On a fresh installation with the service stopped and an empty `/etc/logstash/conf.d/` directory, create a new file named `/etc/logstash/conf.d/heartbeat.conf` that the `logstash` user can read.
This pipeline generates an event every 10 seconds and writes it to standard output.

```ruby
input {
  heartbeat {
    message => "Logstash is running"
    interval => 10
  }
}
output {
  stdout { }
}
```

Test the configuration as the service user.

```sh
sudo -u logstash /usr/share/logstash/bin/logstash --path.settings /etc/logstash --config.test_and_exit
```

If the test succeeds, start the service and look for `Logstash is running` in the journal.

```sh
sudo systemctl start logstash.service
sudo journalctl -u logstash.service -f
```

Press Ctrl+C to stop following the journal.
To remove the example, stop the service and delete only the file you created.

```sh
sudo systemctl stop logstash.service
sudo rm /etc/logstash/conf.d/heartbeat.conf
```

Configure your own pipeline before starting the service again.
