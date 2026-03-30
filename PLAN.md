# Project Plan: Spring Boot + Splunk Local Observability Stack

> **Status:** Planning — not yet implemented  
> **Goal:** A fully local, educational "observability sandbox" that ships structured JSON logs from a Spring Boot application into Splunk Enterprise, wired together exclusively through plain log files.

---

## 1. Feasibility Assessment

All requirements are achievable with stable, well-supported tooling. The table below confirms each requirement is feasible before a single line is written.

| Requirement | Tool / Approach | Status |
|---|---|---|
| Spring Boot project generation via `curl` + `start.spring.io` | `start.spring.io` exposes a `GET /starter.zip` HTTP API; works with `curl` in MinGW/Git Bash | ✅ Confirmed |
| Maven, Java 17, Spring Boot 3.x | All available via `start.spring.io` API parameters | ✅ Confirmed |
| Splunk Enterprise 10.x container | `splunk/splunk:10.0.0` on Docker Hub; standalone single-container mode | ✅ Confirmed |
| File-based Splunk integration (no HEC, no agents) | Splunk `inputs.conf` `[monitor://]` stanza; shared Docker volume | ✅ Confirmed |
| `LoggingEventCompositeJsonEncoder` (logstash-logback-encoder v9) | `net.logstash.logback:logstash-logback-encoder:9.0`; requires Java 17+ | ✅ Confirmed |
| MDC correlation ID via `@Scheduled` | `MDC.put()` / `MDC.clear()` pattern in Spring `@Scheduled` beans | ✅ Confirmed |
| Shell scripts (start / stop / destroy) | `docker compose` CLI; portable Bash | ✅ Confirmed |
| README + architecture doc | Markdown | ✅ Confirmed |

> **Important version note:** Splunk Docker images `9.x` and `10.x` both require `SPLUNK_START_ARGS=--accept-license`. Starting from **10.x** an additional env var `SPLUNK_GENERAL_TERMS=--accept-sgt-current-at-splunk-com` is mandatory. This project now defaults to `10.0.0` and keeps image tag override support via `SPLUNK_IMAGE`.

---

## 2. Architecture Overview

```
┌────────────────────────────────────────────────────────┐
│                      Host Machine                       │
│                                                         │
│   ┌───────────────────────────────────────────────┐    │
│   │           Spring Boot Application              │    │
│   │                                               │    │
│   │  @Scheduled → MDC(correlationId=UUID)         │    │
│   │        │                                      │    │
│   │  ┌─────▼────────────────────────────────┐    │    │
│   │  │ Logback                               │    │    │
│   │  │  ├─ ConsoleAppender (human-readable)  │    │    │
│   │  │  └─ RollingFileAppender               │    │    │
│   │  │     └─ LoggingEventCompositeJsonEncoder│    │    │
│   │  └────────────────┬──────────────────────┘    │    │
│   └───────────────────┼───────────────────────────┘    │
│                        │ writes JSON lines               │
│               ./logs/app.log.json                       │
│                        │ (bind-mounted shared volume)    │
│   ┌────────────────────▼──────────────────────────┐    │
│   │           Splunk Enterprise (Docker)           │    │
│   │                                               │    │
│   │  inputs.conf [monitor:///var/log/springapp/]  │    │
│   │        │ sourcetype=_json                     │    │
│   │        ▼                                      │    │
│   │  Indexer → Search & Dashboard                 │    │
│   │  SplunkWeb http://localhost:8000               │    │
│   └───────────────────────────────────────────────┘    │
└────────────────────────────────────────────────────────┘
```

### Integration Contract

The **only integration point** between the Spring Boot app and Splunk is the filesystem. There is no HEC token, no agent, no TCP socket. The app writes rolling JSON log files to a host directory; Splunk watches that directory via a `monitor://` input configured inside the container at startup.

---

## 3. Project Structure

```
splunk-spring-boot/
│
├── docker/                         # All Docker-related assets (Splunk config)
│   └── splunk/
│       └── default.yml             # Splunk Ansible provisioning config
│                                   #   → injects inputs.conf at startup
│
├── logs/                           # Shared volume (host ↔ Splunk container)
│   └── .gitkeep                    # Keep directory in git; actual .log files gitignored
│
├── scripts/
│   ├── start.sh                    # Generate project (if needed), start Docker Compose
│   ├── stop.sh                     # Stop containers (data preserved)
│   └── destroy.sh                  # Stop + remove containers + volumes
│
├── src/
│   └── main/
│       ├── java/…/
│       │   ├── DemoApplication.java
│       │   └── LogGeneratorScheduler.java   # @Scheduled + MDC correlation ID
│       └── resources/
│           ├── application.yml
│           └── logback-spring.xml           # Dual-appender config
│
├── pom.xml
├── docker-compose.yml
├── README.md
└── ARCHITECTURE.md
```

---

## 4. Component Specifications

### 4.1 Spring Boot Application

**Generation command** (MinGW / Git Bash with `curl`):

```bash
curl -G https://start.spring.io/starter.zip \
  -d type=maven-project \
  -d language=java \
  -d bootVersion=3.4.4 \
  -d groupId=dev.garodriguezlp \
  -d artifactId=splunk-spring-boot \
  -d name=splunk-spring-boot \
  -d javaVersion=17 \
  -d dependencies=web,actuator,lombok \
  -o splunk-spring-boot.zip
```

**Additional Maven dependency** (not available on start.spring.io):

```xml
<dependency>
    <groupId>net.logstash.logback</groupId>
    <artifactId>logstash-logback-encoder</artifactId>
    <version>9.0</version>
</dependency>
```

> `logstash-logback-encoder:9.0` requires Java 17+ and `logback-classic >= 1.5.0`. Spring Boot 3.x ships `logback-classic:1.5.x` by default — no version conflicts.

**Scheduler bean** (`LogGeneratorScheduler.java`):

- Annotated with `@Component` + `@EnableScheduling`
- Fixed-rate method (e.g., every 5 seconds)
- At the start of each invocation: `MDC.put("correlationId", UUID.randomUUID().toString())`
- At the end of each invocation: `MDC.clear()`
- Logs at multiple levels (`INFO`, `WARN`, `DEBUG`) with `StructuredArguments` to inject extra JSON fields

**application.yml**:

```yaml
spring:
  application:
    name: splunk-spring-boot

logging:
  config: classpath:logback-spring.xml

app:
  logging:
    file-path: logs/app.log.json
```

---

### 4.2 Logback Configuration (`logback-spring.xml`)

Two appenders in parallel:

| Appender | Target | Encoder | Purpose |
|---|---|---|---|
| `CONSOLE` | stdout | `PatternLayoutEncoder` (human-readable) | Local dev readability |
| `FILE_JSON` | `logs/app.log.json` | `LoggingEventCompositeJsonEncoder` | Splunk ingestion |

**JSON Appender key points:**

- Uses `LoggingEventCompositeJsonEncoder` (the "composite" variant, not the simpler `LogstashEncoder`), providing full control over which fields are emitted
- Providers configured: `timestamp`, `version`, `logLevel`, `loggerName`, `threadName`, `message`, `mdc` (captures `correlationId` automatically), `stackTrace`
- Rolling policy: `TimeBasedRollingPolicy`, daily rollover, max 7 days history — prevents unbounded disk growth
- File path: `${app.logging.file-path}` resolved from Spring property, defaulting to `logs/app.log.json`

**Sample JSON log line output:**

```json
{
  "@timestamp": "2026-03-30T10:15:30.123+00:00",
  "@version": "1",
  "level": "INFO",
  "logger_name": "dev.garodriguezlp.LogGeneratorScheduler",
  "thread_name": "scheduling-1",
  "message": "Scheduled task executed",
  "correlationId": "a3f2c1d4-...",
  "taskName": "heartbeat"
}
```

---

### 4.3 Docker Compose (`docker-compose.yml`)

Single service: `splunk`.

```yaml
services:
  splunk:
    image: ${SPLUNK_IMAGE:-splunk/splunk:10.0.0}
    environment:
      SPLUNK_START_ARGS: --accept-license
      SPLUNK_GENERAL_TERMS: --accept-sgt-current-at-splunk-com
      SPLUNK_PASSWORD: changeme123
      SPLUNK_DEFAULTS_URL: ""         # unused; config via bind-mounted default.yml
    ports:
      - "8000:8000"   # SplunkWeb
      - "8089:8089"   # Management API
    volumes:
      - ./docker/splunk/default.yml:/tmp/defaults/default.yml:ro
      - ./logs:/var/log/springapp:ro  # shared log volume (read-only for Splunk)
      - splunk-data:/opt/splunk/var   # persist indexes across restarts
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8000"]
      interval: 30s
      timeout: 10s
      retries: 5

volumes:
  splunk-data:
```

---

### 4.4 Splunk Configuration (`docker/splunk/default.yml`)

The `docker-splunk` image uses an Ansible-based provisioner that reads `default.yml`, which supports injecting arbitrary Splunk `.conf` file content via the `splunk.conf` key. This is the idiomatic approach for seeding configuration into the Splunk Docker image without baking a custom `Dockerfile`.

```yaml
---
splunk:
  conf:
    - key: inputs
      value:
        directory: /opt/splunk/etc/system/local
        content:
          monitor:///var/log/springapp:
            index: main
            sourcetype: _json
            recursive: true
            followTail: 0
```

This generates `/opt/splunk/etc/system/local/inputs.conf` at container startup:

```ini
[monitor:///var/log/springapp]
index = main
sourcetype = _json
recursive = true
followTail = 0
```

> **Why `_json` sourcetype?** Splunk's built-in `_json` sourcetype auto-parses JSON lines, extracts fields automatically, and makes them available for search without additional transforms. The structured output from `logstash-logback-encoder` (one JSON object per line) aligns perfectly with this sourcetype.

---

### 4.5 Shell Scripts

All scripts live in `scripts/` and use `docker compose` (V2 CLI).

| Script | Command | Behavior |
|---|---|---|
| `start.sh` | `docker compose up -d` | Start Splunk and spring boot app (if you want using maven) in background; wait for health |
| `stop.sh` | `docker compose stop` | Graceful stop; preserves `splunk-data` volume |
| `destroy.sh` | `docker compose down -v` | Stop + remove containers **and** named volumes (destructive — confirms before running) |

Scripts will:
- Export `SPLUNK_PASSWORD` from a `.env` file (gitignored) or prompt the user
- Print the Splunk UI URL on successful start
- Include a readiness loop for `start.sh` that polls `http://localhost:8000` before returning

---

## 5. Data Flow — Step by Step

1. **App starts** → Logback initializes two appenders; `logs/` directory created if absent
2. **Scheduler fires** every 5 seconds:
   - A `UUID` is placed into `MDC["correlationId"]`
   - Several log statements are emitted at different levels
   - `MDC.clear()` is called to prevent context leakage
3. **Logback `FILE_JSON` appender** encodes each `ILoggingEvent` as a single-line JSON object and appends it to `logs/app.log.json`
4. **Splunk `monitor://` input** tails that file, tokenises on newline, and indexes each line as a separate Splunk event
5. **SplunkWeb** (`localhost:8000`) allows ad-hoc searches, dashboard creation, and alerting over the indexed events

**Search example in Splunk:**

```
index=main sourcetype=_json correlationId=* | table _time, level, message, correlationId
```

---

## 6. Comparison with Loki + Promtail + Grafana

| Concern | Loki Stack | Splunk (this project) |
|---|---|---|
| Components | Loki + Promtail + Grafana (3 containers) | Splunk Enterprise (1 container — all-in-one) |
| Log ingestion | Log labels + push model (Promtail → Loki) | File tail / pull model (`monitor://`) |
| Query language | LogQL | SPL (Search Processing Language) |
| Structured fields | Label-based (limited key cardinality) | Full JSON field extraction — ad-hoc without schema |
| Local dev license | Open source, free | Splunk Developer License (500 MB/day) |
| Setup complexity | Medium (3 configs) | Low–Medium (single `default.yml`) |
| Dashboards | Grafana | SplunkWeb (built-in) |

Splunk's advantage for this use case: a single container ships indexing, dashboarding, and search. The file-based integration pattern is directly analogous to the Promtail approach you already know.

---

## 7. Known Constraints and Mitigation

| Constraint | Details | Mitigation |
|---|---|---|
| Splunk image size | `splunk/splunk:10.0.0` is ~1.5 GB+ | Pull once; persistent volume preserves indexes |
| First-start latency | Splunk takes ~60–90 s to become healthy | `start.sh` includes a readiness poll loop |
| File monitoring latency | Splunk polls the monitored file, not inotify inside Docker | Latency is typically < 5 s; acceptable for dev/obs |
| Log file permissions | Splunk runs as user `splunk` (non-root); needs read access to mounted log files | Mount volume with default permissions; Splunk can read world-readable files |
| Windows host paths | On Windows with Docker Desktop, bind mounts use WSL2 or Hyper-V | Scripts use relative paths; `./logs` resolves correctly under WSL2 |
| `logstash-logback-encoder` + Spring Boot BOM | Spring Boot manages `logback-classic`; encoder 9.0 needs `>= 1.5.0` | Spring Boot 3.4.x ships 1.5.x — no override needed |

---

## 8. Documents to be Created

| File | Content |
|---|---|
| `README.md` | Quick-start (3 commands), prerequisites, ports, default credentials |
| `ARCHITECTURE.md` | Detailed technical design: data flow, component decisions, Splunk config explanation, Logback schema |
| `PLAN.md` | This file |

---

## 9. Implementation Checklist (for later)

- [ ] Run `curl` against `start.spring.io` to generate the Maven project
- [ ] Unzip and initialize repository
- [ ] Add `logstash-logback-encoder` dependency to `pom.xml`
- [ ] Implement `LogGeneratorScheduler` with MDC and multi-level logging
- [ ] Write `logback-spring.xml` (Console + File/JSON dual appenders)
- [ ] Create `docker/splunk/default.yml` with `inputs.conf` injection
- [ ] Write `docker-compose.yml`
- [ ] Create `logs/.gitkeep`; add `logs/*.log*` to `.gitignore`
- [ ] Write `scripts/start.sh`, `scripts/stop.sh`, `scripts/destroy.sh`
- [ ] Write `README.md`
- [ ] Write `ARCHITECTURE.md`
- [ ] Smoke test: start stack, verify events appear in Splunk Search (`index=main sourcetype=_json`)
