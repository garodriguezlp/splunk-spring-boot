# Architecture & Technical Reference

## splunk-spring-boot

> Deep-dive into how structured logs travel from a Spring Boot JVM to searchable Splunk events — with full explanations
> of every Splunk concept, the Logback pipeline, and a comprehensive SPL query guide.

---

## Table of Contents

1. [System Overview](#1-system-overview)
2. [Data Flow — Step by Step](#2-data-flow--step-by-step)
3. [Spring Boot Application](#3-spring-boot-application)
    - 3.1 [Scheduler & MDC Correlation](#31-scheduler--mdc-correlation)
    - 3.2 [Structured Arguments](#32-structured-arguments)
    - 3.3 [Logback Dual-Appender Pipeline](#33-logback-dual-appender-pipeline)
    - 3.4 [JSON Log Schema](#34-json-log-schema)
4. [Splunk Concepts](#4-splunk-concepts)
    - 4.1 [Architecture of a Splunk Instance](#41-architecture-of-a-splunk-instance)
    - 4.2 [Indexes](#42-indexes)
    - 4.3 [Source, Sourcetype, Host](#43-source-sourcetype-host)
    - 4.4 [Inputs: How Splunk Reads Data](#44-inputs-how-splunk-reads-data)
    - 4.5 [Field Extraction and `_json` Sourcetype](#45-field-extraction-and-_json-sourcetype)
    - 4.6 [The `inputs.conf` Monitor Stanza](#46-the-inputsconf-monitor-stanza)
    - 4.7 [How `docker-splunk` Provisions Config](#47-how-docker-splunk-provisions-config)
5. [Integration Contract: Filesystem Bridge](#5-integration-contract-filesystem-bridge)
6. [SPL Query Jumpstarters](#6-spl-query-jumpstarters)
    - 6.1 [Basic Search](#61-basic-search)
    - 6.2 [Field Filtering](#62-field-filtering)
    - 6.3 [Correlation by ID](#63-correlation-by-id)
    - 6.4 [Aggregation and Stats](#64-aggregation-and-stats)
    - 6.5 [Time-Based Analysis](#65-time-based-analysis)
    - 6.6 [Error Investigation](#66-error-investigation)
    - 6.7 [SPL Cheat Sheet](#67-spl-cheat-sheet)
7. [Configuration Files Reference](#7-configuration-files-reference)
8. [Spring Boot Config Reference](#8-spring-boot-config-reference)
9. [Known Constraints](#9-known-constraints)

---

## 1. System Overview

```
+---------------------------------------------------------------------+
|                             Host Machine                            |
|                                                                     |
|  +---------------------------------------------------------------+  |
|  |                     Spring Boot Application                   |  |
|  |                                                               |  |
|  |  @Scheduled (every 5s)                                        |  |
|  |    └─ MDC.put("correlationId", UUID)                          |  |
|  |        └─ log.info/warn/debug + StructuredArguments           |  |
|  |                                                               |  |
|  |  +---------------------------------------------------------+  |  |
|  |  |                         Logback                         |  |  |
|  |  |                                                         |  |  |
|  |  |  ├─ ConsoleAppender (PatternLayoutEncoder)              |  |  |
|  |  |  └─ RollingFileAppender                                 |  |  |
|  |  |         └─ LoggingEventCompositeJsonEncoder             |  |  |
|  |  +---------------------------------------------------------+  |  |
|  |                                                               |  |
|  |            writes one JSON object per line                    |  |
|  |                            │                                  |  |
|  |                            ▼                                  |  |
|  |                   ./logs/app.log.json                         |  |
|  |                 (bind-mounted Docker volume)                  |  |
|  +----------------------------│----------------------------------+  |
|                              ▼                                      |
|  +---------------------------------------------------------------+  |
|  |               Splunk Enterprise 10.x (Docker)                 |  |
|  |                                                               |  |
|  |  inputs.conf                                                  |  |
|  |    [monitor:///var/log/springapp]                             |  |
|  |    sourcetype = _json                                         |  |
|  |                                                               |  |
|  |  Pipeline: Input → Parsing → Indexing → Storage               |  |
|  |                                                               |  |
|  |  Indexes: main (events searchable by SPL)                     |  |
|  |                                                               |  |
|  |  SplunkWeb: http://localhost:8000                             |  |
|  +---------------------------------------------------------------+  |
+---------------------------------------------------------------------+
```

**Key principle:** the only integration point between the app and Splunk is the filesystem. No HEC endpoint, no Splunk
Forwarder, no TCP socket. This makes the setup simpler to understand and debug.

---

## 2. Data Flow — Step by Step

| Step                    | What Happens                                                                                                                                                                           |
|-------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **1 — App starts**      | Spring Boot initializes; Logback reads `logback-spring.xml` and opens `logs/app.log.json` for writing                                                                                  |
| **2 — Scheduler fires** | Every 5 s, `LogGeneratorScheduler.generateLogs()` runs                                                                                                                                 |
| **3 — MDC stamped**     | `MDC.put("correlationId", UUID)` injects a unique ID that will appear in every log statement within this invocation                                                                    |
| **4 — Log statements**  | `log.info/warn/debug` + `StructuredArguments.kv()` emit events to both appenders                                                                                                       |
| **5 — Console**         | `PatternLayoutEncoder` formats a human-readable line to stdout                                                                                                                         |
| **6 — File**            | `LoggingEventCompositeJsonEncoder` serializes the full `ILoggingEvent` — including MDC map and key-value pairs — as a single JSON line appended to `app.log.json`                      |
| **7 — Splunk monitor**  | The `monitor://` input has opened a file-tail on `/var/log/springapp/app.log.json` (the container-side path of the bind mount). Every new line triggers an event pipeline run          |
| **8 — Event pipeline**  | Splunk `inputs → parsing → merging → typing → indexing` pipeline processes the raw line; `_json` sourcetype instructs the indexer to extract all top-level JSON keys as indexed fields |
| **9 — Stored**          | The event lands in the `main` index with metadata: `_time` (from `@timestamp`), `source`, `sourcetype`, `host`, plus all extracted JSON fields                                         |
| **10 — Searchable**     | SPL queries via SplunkWeb can filter, aggregate, and chart the events in real time                                                                                                     |

---

## 3. Spring Boot Application

### 3.1 Scheduler & MDC Correlation

`LogGeneratorScheduler` is a `@Component` with `@Scheduled(fixedRate = 5000)`. `@EnableScheduling` is placed on
`SplunkSpringBootApplication`.

```java
MDC.put("correlationId", UUID.randomUUID().toString());
MDC.put("component", "scheduler");
// ... log statements ...
MDC.clear();  // always in a finally block — prevents context leaks across thread-pool reuse
```

**MDC (Mapped Diagnostic Context)** is a thread-local `Map<String, String>` that Logback automatically serialises into
every log event produced on that thread. The `<mdc/>` provider in `LoggingEventCompositeJsonEncoder` flattens the entire
MDC map as top-level JSON fields:

```json
{
  "@timestamp": "...",
  "message": "Scheduled task started",
  "correlationId": "a3f2c1d4-8b2e-4c91-91f7-e2b3a7d0c3f1",
  "component": "scheduler",
  ...
}
```

`MDC.clear()` in `finally` is **critical** when using a thread pool: Spring's scheduler reuses threads, so leftover MDC
values from a previous invocation would bleed into the next.

---

### 3.2 Structured Arguments

`StructuredArguments` from `logstash-logback-encoder` adds extra fields directly to the JSON output **without**
concatenating them into the human-readable message:

```java
log.info("Scheduled task started",
         StructuredArguments.kv("taskName", taskName),
    StructuredArguments.

kv("tick",tickCount));
```

Console output:

```
2026-03-30 10:15:30.123 [scheduling-1] INFO  ...Scheduler [...] - Scheduled task started taskName=heartbeat tick=1
```

JSON output:

```json
{
  "message": "Scheduled task started",
  "taskName": "heartbeat",
  "tick": 1
}
```

The KV pairs appear as flat JSON keys, making them **directly filterable in Splunk** (`taskName=heartbeat`).

---

### 3.3 Logback Dual-Appender Pipeline

`logback-spring.xml` configures two appenders running in parallel:

```
ILoggingEvent
     ├──► CONSOLE  (PatternLayoutEncoder)
     │        └── stdout
     └──► FILE_JSON (LoggingEventCompositeJsonEncoder)
              └── logs/app.log.json  (rolling, daily, 7-day retention)
```

**Why `LoggingEventCompositeJsonEncoder` instead of `LogstashEncoder`?**

`LogstashEncoder` is a convenience wrapper that ships a fixed set of providers. `LoggingEventCompositeJsonEncoder` lets
you declare exactly which providers to include and in what order — giving full control over the schema without writing
custom serializers.

Providers used in this project:

| Provider       | Output field   | Notes                               |
|----------------|----------------|-------------------------------------|
| `<timestamp>`  | `@timestamp`   | UTC ISO-8601                        |
| `<logLevel>`   | `level`        | `INFO`, `WARN`, `DEBUG`, `ERROR`    |
| `<loggerName>` | `logger`       | Shortened to 36 chars               |
| `<threadName>` | `thread`       | e.g. `scheduling-1`                 |
| `<message>`    | `message`      | The log message string              |
| `<mdc/>`       | (all MDC keys) | Flattened into root JSON object     |
| `<arguments/>` | (all kv args)  | StructuredArguments key-value pairs |
| `<stackTrace>` | `stackTrace`   | Only present on exceptions          |

---

### 3.4 JSON Log Schema

Every line in `app.log.json` looks like:

```json
{
  "@timestamp": "2026-03-30T10:15:30.123Z",
  "level": "INFO",
  "logger": "d.g.s.LogGeneratorScheduler",
  "thread": "scheduling-1",
  "message": "Scheduled task completed successfully",
  "correlationId": "a3f2c1d4-8b2e-4c91-91f7-e2b3a7d0c3f1",
  "component": "scheduler",
  "taskName": "heartbeat",
  "tick": 3,
  "durationMs": 87
}
```

---

## 4. Splunk Concepts

### 4.1 Architecture of a Splunk Instance

A single Splunk Enterprise node (as used here) combines four logical roles:

```
+-----------------------------------------------------------+
|               Splunk Enterprise (single node)             |
|                                                           |
| +-------------+     +-------------+     +-------------+   |
| |  Forwarder  |     |   Indexer   |     | Search Head |   |
| |  (inputs)   |     |  (pipeline) |     | (SPL engine)|   |
| +-------------+     +-------------+     +-------------+   |
|        |                  |                  |            |
|        +------------------+------------------+            |
|                           |                               |
|                           V                               |
|                                                           |
|                 /opt/splunk/var/                          |
|           lib/splunk/defaultdb/db/...                     |
|           (TSIDX + rawdata buckets)                       |
|                                                           |
+-----------------------------------------------------------+
```

- **Forwarder role** (here: built-in `monitor://` input): watches files and forwards raw lines into the indexing
  pipeline.
- **Indexer role**: runs the pipeline: `input → parsing → merging → typing → indexing → storage`.
- **Search Head role**: accepts SPL queries, fans them out over index buckets, and aggregates results.

In production, these are separate machines for scale. For local dev, one container does all three.

---

### 4.2 Indexes

An **index** is Splunk's unit of data storage and access control. Think of it as a dataset or a named bucket of events.

Each index is stored as a set of **buckets** on disk (`/opt/splunk/var/lib/splunk/<index-name>/`). A bucket is a
directory that contains:

- **Raw data** (`rawdata/`): the original event text, compressed.
- **TSIDX files**: a time-series inverted index that maps field/value pairs → event IDs, enabling fast `field=value`
  lookups.
- **Metadata** (`Strings.data`, `SegInfo.csv`): bucket boundaries, source info.

#### Bucket Lifecycle

```
Hot bucket   → Warm bucket → Cold bucket → Frozen (deleted or archived)
(actively writing)  (read-only, recent)  (read-only, older)
```

| Bucket State | Description                                                                |
|--------------|----------------------------------------------------------------------------|
| **Hot**      | Currently receiving new events. Only one hot bucket per index per indexer. |
| **Warm**     | Rolled from hot; read-only. Multiple warm buckets exist per index.         |
| **Cold**     | Moved to cold storage path (can be cheap disk). Still searchable.          |
| **Frozen**   | Deleted or archived when max retention is reached.                         |

#### Built-in Indexes

| Index       | Purpose                                |
|-------------|----------------------------------------|
| `main`      | Default index for user data            |
| `_internal` | Splunk's own operational metrics       |
| `_audit`    | Audit trail (searches, config changes) |
| `history`   | Search job history                     |

This project writes to `main`. In real environments you'd create a dedicated index per application (e.g.
`index=springapp`) for isolation and retention control.

---

### 4.3 Source, Sourcetype, Host

Every Splunk event has three critical metadata fields automatically attached at index time:

| Field        | Value in this project             | Meaning                                                           |
|--------------|-----------------------------------|-------------------------------------------------------------------|
| `source`     | `/var/log/springapp/app.log.json` | The exact file path that produced the event                       |
| `sourcetype` | `_json`                           | The **data format** — tells Splunk's parser how to extract fields |
| `host`       | container hostname                | The machine that sent the data                                    |

**`sourcetype`** is the most important metadata field. It controls:

1. Which line-breaking rules to apply (how raw bytes are split into events).
2. Which field extraction transforms to run.
3. How timestamps are discovered and parsed.

`_json` is a Splunk built-in sourcetype that activates the JSON parser: it splits on newlines, then walks the top-level
JSON object and creates indexed fields for every key.

---

### 4.4 Inputs: How Splunk Reads Data

Splunk supports many input types (`inputs.conf`):

| Input Type           | Stanza                | Use Case                                   |
|----------------------|-----------------------|--------------------------------------------|
| File monitor         | `[monitor://path]`    | Tail files/directories on the same machine |
| Network (TCP)        | `[tcp://port]`        | Receive data over TCP                      |
| UDP                  | `[udp://port]`        | Syslog, SNMP traps                         |
| HTTP Event Collector | `[http]`              | Push data over HTTP (HEC)                  |
| Scripted inputs      | `[script://cmd]`      | Run a command and index stdout             |
| Windows Event Log    | `[WinEventLog://...]` | Windows-specific                           |

**This project uses `monitor://`** — the simplest and most direct approach. Splunk behaves like `tail -F`: it keeps a
checkpoint (seek position) per monitored file in `$SPLUNK_HOME/var/lib/splunk/fishbucket/` so it survives restarts.

---

### 4.5 Field Extraction and `_json` Sourcetype

When Splunk receives an event with `sourcetype=_json`, it runs the **JSON KV extraction** automatically:

```
Raw line (one JSON object):
{"@timestamp":"2026-03-30T10:15:30Z","level":"INFO","message":"...","correlationId":"abc-123","taskName":"heartbeat"}

Extracted fields in Splunk's event store:
  @timestamp  = 2026-03-30T10:15:30Z
  level       = INFO
  message     = ...
  correlationId = abc-123
  taskName    = heartbeat
  (plus automatic: _time, source, sourcetype, host, _raw)
```

All extracted fields are stored in the **TSIDX** and can be used in SPL `WHERE` clauses, `stats`, `chart`, `table`
commands without any additional props/transforms configuration.

#### `_time` vs `@timestamp`

Splunk's internal event time is `_time` (a Unix epoch). When `sourcetype=_json`, Splunk looks for a timestamp in the
event body. By default it tries common fields like `time`, `timestamp`, `@timestamp`. If it finds `@timestamp` in
ISO-8601 format, it uses it for `_time`. You can verify:
`index=main | eval diff=_time - strptime(@timestamp,"%Y-%m-%dT%H:%M:%S.%3NZ") | table _time, @timestamp, diff`.

---

### 4.6 The `inputs.conf` Monitor Stanza

The complete stanza generated and used in this project:

```ini
[monitor:///var/log/springapp]
index = main
sourcetype = _json
recursive = true
followTail = 0
```

| Setting            | Value                | Meaning                                                                                      |
|--------------------|----------------------|----------------------------------------------------------------------------------------------|
| `[monitor://path]` | `/var/log/springapp` | Watch this directory (matches all files)                                                     |
| `index`            | `main`               | Route events to the `main` index                                                             |
| `sourcetype`       | `_json`              | Parse as newline-delimited JSON                                                              |
| `recursive`        | `true`               | Also watch subdirectories                                                                    |
| `followTail`       | `0`                  | Start reading from the **beginning** of new files; `1` means only new lines (like `tail -f`) |

> `followTail=0` is important for the first run: if the app writes logs before Splunk starts monitoring, `followTail=0`
> ensures all historical lines in the file are indexed.

---

### 4.7 How `docker-splunk` Provisions Config

The `splunk/splunk:10.0.0` image uses an **Ansible-based entrypoint** (`/sbin/entrypoints/docker_entrypoint.py`) that:

1. Reads `/tmp/defaults/default.yml` (our bind-mounted config).
2. Merges it with built-in Ansible variable defaults.
3. Runs Ansible playbooks that generate Splunk `.conf` files and start `splunkd`.

The `splunk.conf` key in `default.yml` maps directly to `inputs.conf`/`outputs.conf`/etc.:

```yaml
splunk:
  conf:
    - key: inputs           # → generates inputs.conf
      value:
        directory: /opt/splunk/etc/system/local   # config directory
        content:
          monitor:///var/log/springapp: # stanza name
            index: main                           # stanza key = value
            sourcetype: _json
```

This is the **idiomatic and recommended** approach for seeding Splunk config at container startup — no custom
`Dockerfile`, no `COPY` of conf files, fully declarative.

---

## 5. Integration Contract: Filesystem Bridge

```
App (JVM)                    Filesystem Bridge                  Splunk
──────────                   ─────────────────                  ──────
Logback                      ./logs/ (host)                     monitor://
RollingFileAppender    ─────► app.log.json         ◄──────────  /var/log/springapp/
writes JSON lines            ▲                ▲                  (docker bind mount)
                             │                │
                  Docker volume bind mount (read-write for app, read-only for Splunk)
```

**Why this pattern?**

| Concern            | File-based                             | HEC (HTTP Event Collector)    |
|--------------------|----------------------------------------|-------------------------------|
| Network dependency | None                                   | Requires HTTP reachability    |
| Backpressure       | OS write buffer                        | Must handle HTTP 503/429      |
| Debugging          | `cat logs/app.log.json`                | Requires running HEC endpoint |
| Production use     | Not recommended (Forwarder preferred)  | Yes                           |
| Learning value     | High — see exactly what Splunk ingests | Medium                        |

For local learning, the filesystem approach is ideal: you can inspect the exact bytes Splunk consumes, verify field
names, and understand the pipeline without network concerns.

---

## 6. SPL Query Jumpstarters

SPL (Search Processing Language) is a pipeline-based query language. Commands are chained with `|`:

```
<search terms> | command1 args | command2 args | ...
```

### 6.1 Basic Search

```spl
index=main sourcetype=_json
```

Returns all events. Always specify `index=` for performance.

```spl
index=main sourcetype=_json earliest=-15m
```

Last 15 minutes.

```spl
index=main sourcetype=_json earliest=-1h latest=now
```

Explicit time range.

---

### 6.2 Field Filtering

```spl
index=main sourcetype=_json level=INFO
```

Filter by extracted field.

```spl
index=main sourcetype=_json level!=DEBUG
```

Negation.

```spl
index=main sourcetype=_json level=INFO taskName=heartbeat
```

Multiple field filters (AND by default).

```spl
index=main sourcetype=_json (level=WARN OR level=ERROR)
```

OR condition.

```spl
index=main sourcetype=_json | table _time, level, message, correlationId, taskName
```

Select specific columns.

```spl
index=main sourcetype=_json | fields - _raw, punct
```

Exclude noisy default fields.

---

### 6.3 Correlation by ID

Given a `correlationId` value from the console logs:

```spl
index=main sourcetype=_json correlationId="a3f2c1d4-8b2e-4c91-91f7-e2b3a7d0c3f1"
| sort _time
| table _time, level, message, taskName, durationMs
```

Find all unique correlation IDs in the last hour:

```spl
index=main sourcetype=_json earliest=-1h
| stats count by correlationId
| sort -count
```

---

### 6.4 Aggregation and Stats

Count events by level:

```spl
index=main sourcetype=_json
| stats count by level
```

Events by task and level:

```spl
index=main sourcetype=_json
| stats count by taskName, level
| sort taskName, level
```

Average, min, max duration:

```spl
index=main sourcetype=_json durationMs=*
| stats avg(durationMs) as avgMs, min(durationMs) as minMs, max(durationMs) as maxMs by taskName
```

Rate of events per minute:

```spl
index=main sourcetype=_json
| bin _time span=1m
| stats count by _time
| sort _time
```

---

### 6.5 Time-Based Analysis

Events over time (good for timechart):

```spl
index=main sourcetype=_json
| timechart span=1m count by level
```

Find gaps in scheduling (tasks that didn't fire):

```spl
index=main sourcetype=_json message="Scheduled task started"
| sort _time
| streamstats current=false last(_time) as prevTime
| eval gapSeconds = _time - prevTime
| where gapSeconds > 10
| table _time, correlationId, taskName, gapSeconds
```

---

### 6.6 Error Investigation

Find all errors:

```spl
index=main sourcetype=_json level=ERROR
| table _time, message, correlationId, stackTrace
```

Group errors by class:

```spl
index=main sourcetype=_json level=ERROR errorClass=*
| stats count by errorClass
| sort -count
```

Warnings with their surrounding context (by correlationId):

```spl
index=main sourcetype=_json level=WARN earliest=-30m
| join correlationId [
    search index=main sourcetype=_json level=INFO
    | fields correlationId, message, _time
  ]
| table _time, correlationId, message, taskName
```

---

### 6.7 SPL Cheat Sheet

| Command       | Purpose                               | Example                                                    |
|---------------|---------------------------------------|------------------------------------------------------------|
| `search`      | Implicit first command; filter events | `level=ERROR taskName=heartbeat`                           |
| `table`       | Select and format columns             | `\| table _time, level, message`                           |
| `stats`       | Aggregate with functions              | `\| stats count, avg(durationMs) by taskName`              |
| `timechart`   | Stats over time intervals             | `\| timechart span=1m count by level`                      |
| `eval`        | Compute new fields                    | `\| eval latencyCategory=if(durationMs>100,"slow","fast")` |
| `where`       | Filter on computed fields             | `\| where durationMs > 100`                                |
| `sort`        | Order results                         | `\| sort -_time`                                           |
| `head / tail` | Limit results                         | `\| head 20`                                               |
| `rex`         | Regex field extraction                | `\| rex field=message "task=(?<t>\w+)"`                    |
| `rename`      | Rename fields                         | `\| rename durationMs as duration_ms`                      |
| `dedup`       | Remove duplicates                     | `\| dedup correlationId`                                   |
| `bin`         | Bucket _time                          | `\| bin _time span=5m`                                     |
| `join`        | SQL-style join                        | `\| join correlationId [search ...]`                       |
| `lookup`      | Enrich from a CSV lookup table        | `\| lookup tasks.csv taskName OUTPUT description`          |
| `fields +/-`  | Include/exclude fields                | `\| fields - _raw, punct`                                  |
| `strptime`    | Parse string to epoch                 | `\| eval t=strptime(@timestamp,"%Y-%m-%dT%H:%M:%S.%3NZ")`  |
| `strftime`    | Format epoch to string                | `\| eval ts=strftime(_time, "%H:%M:%S")`                   |

**SPL Logical Operators:**

```spl
level=ERROR AND taskName=heartbeat   # AND (default when space-separated)
level=WARN OR level=ERROR            # OR
NOT level=DEBUG                      # NOT
(level=WARN OR level=ERROR) taskName=cache-refresh   # grouping
```

---

## 7. Configuration Files Reference

### `docker-compose.yml`

```yaml
services:
  splunk:
    image: ${SPLUNK_IMAGE:-splunk/splunk:10.0.0}  # Pinned major + configurable fallback tag
    environment:
      SPLUNK_START_ARGS: --accept-license   # Required for 9.x/10.x
      SPLUNK_GENERAL_TERMS: --accept-sgt-current-at-splunk-com  # Required for 10.x
      SPLUNK_PASSWORD: changeme123          # Admin UI password
    ports:
      - "8000:8000"                         # SplunkWeb
      - "8089:8089"                         # REST API
    volumes:
      - ./docker/splunk/default.yml:/tmp/defaults/default.yml:ro  # Provisioning
      - ./logs:/var/log/springapp:ro                               # Log bridge (read-only)
      - splunk-data:/opt/splunk/var                                # Persistent index storage
```

**Why `splunk-data` named volume?** Splunk's TSIDX index files live in `/opt/splunk/var`. A named volume survives
`docker compose stop` / `start` cycles, preserving already-indexed events. `docker compose down -v` removes it.

### `docker/splunk/default.yml`

Controls Splunk's Ansible provisioner. The `splunk.conf` section injects raw `.conf` content:

```yaml
splunk:
  conf:
    - key: inputs           # inputs.conf
      value:
        directory: /opt/splunk/etc/system/local
        content:
          monitor:///var/log/springapp:
            index: main
            sourcetype: _json
            recursive: true
            followTail: "0"
```

> Note: `followTail` must be quoted as a string (`"0"`) in YAML to prevent the Ansible provisioner from casting it to a
> boolean.

### `logback-spring.xml`

Key decisions:

1. **`<springProperty>`** reads `app.logging.file-path` from Spring's `Environment`, allowing the log path to be
  overridden by environment variable or `application.yml` without touching XML.
2. **`LoggingEventCompositeJsonEncoder`** with explicit `<providers>` gives deterministic field order and names.
3. **`<mdc/>`** and **`<arguments/>`** are separate providers: `mdc` flattens the MDC thread-local map; `arguments`
   extracts `StructuredArguments.kv()` pairs. Both produce top-level JSON fields.
4. **Daily rolling with 7-day retention** prevents unbounded disk growth in long-running local sessions.

---

## 8. Spring Boot Config Reference

### `application.yml`

```yaml
spring:
  application:
    name: splunk-spring-boot
  task:
    scheduling:
      pool:
        size: 2

logging:
  config: classpath:logback-spring.xml

app:
  logging:
    file-path: logs/app.log.json

management:
  endpoints:
    web:
      exposure:
        include:
          - health
          - info
          - metrics
```

### Override log path at startup

```bash
java -jar target/splunk-spring-boot-0.0.1-SNAPSHOT.jar \
  --app.logging.file-path=/custom/path/app.log.json
```

Or via environment variable:

```bash
APP_LOGGING_FILE_PATH=/custom/path/app.log.json java -jar target/*.jar
```

### `pom.xml` — key dependencies

```xml
<!-- Spring Boot 3.5.3 — auto-manages logback-classic 1.5.x -->
<parent>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-parent</artifactId>
    <version>3.5.3</version>
</parent>

        <!-- logstash-logback-encoder 9.0: requires logback-classic >= 1.5.0 -->
        <!-- Spring Boot 3.5.x ships logback-classic 1.5.x — no version conflict -->
<dependency>
<groupId>net.logstash.logback</groupId>
<artifactId>logstash-logback-encoder</artifactId>
<version>9.0</version>
</dependency>
```

---

## 9. Known Constraints

| Constraint                    | Details                                                                                                                                       | Mitigation                                                                     |
|-------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------|
| Splunk image pull time        | `splunk/splunk:10.0.0` is large (~1.5 GB+)                                                                                                     | Pull once; persistent volume preserves indexes                                 |
| First-start latency           | Splunk takes ~60–90 s to initialize on first run                                                                                              | `start.sh` polls `localhost:8000` before starting the Java app                 |
| Monitor polling (not inotify) | Inside a Docker container, Splunk polls the monitored file rather than using `inotify`. Latency is typically < 5 s                            | Acceptable for local dev                                                       |
| File permissions              | Splunk runs as user `splunk`; needs read access to mounted files                                                                              | Default Docker Desktop bind mount permissions allow world-readable access      |
| Windows bind mounts           | Docker Desktop uses WSL2/Hyper-V; relative paths in `./logs` resolve correctly                                                                | Use Git Bash or WSL2 terminal to run scripts                                   |
| `followTail=0` on restart     | If the app writes new logs while Splunk is stopped, all lines will be re-indexed when Splunk restarts unless the fishbucket checkpoint exists | The named volume `splunk-data` persists the fishbucket, preventing re-indexing |
| Splunk 10 terms acceptance    | Splunk 10.x requires `SPLUNK_GENERAL_TERMS=--accept-sgt-current-at-splunk-com` in addition to `--accept-license`                              | Set both env vars in Compose                                                   |
| logstash-logback-encoder 9.0  | Requires logback-classic >= 1.5.0                                                                                                             | Spring Boot 3.5.x ships 1.5.x — no override needed                             |
