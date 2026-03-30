# splunk-spring-boot

A local observability sandbox that ships structured JSON logs from a **Spring Boot 3.x** application into **Splunk
Enterprise 10.x**, wired together exclusively through the filesystem — no HEC tokens, no agents, no TCP sockets.

Built for learning how Splunk ingests and indexes structured application logs.

---

## Prerequisites

| Tool                      | Version                                                          |
|---------------------------|------------------------------------------------------------------|
| Java                      | 21+                                                              |
| Maven (or use `./mvnw`)   | 3.9+                                                             |
| Docker + Docker Compose   | Any recent version (`docker-compose` or `docker compose` plugin) |
| Git Bash / WSL2 (Windows) | For shell scripts                                                |

---

## Quick Start (3 steps)

```bash
# 1. Clone the repo
git clone https://github.com/garodriguezlp/splunk-spring-boot.git
cd splunk-spring-boot

# 2. Build the app and start Splunk
./scripts/start.sh

# 3. Open Splunk and run your first search
#    URL:  http://localhost:8000
#    User: admin
#    Pass: changeme123
```

Once the app is running, paste this into the Splunk search bar:

```
index=main sourcetype=_json | head 20
```

You should see JSON log events from the Spring Boot scheduler within ~5–15 seconds of the first log batch being flushed.

---

## What Happens Under the Hood

1. **Spring Boot** starts a `@Scheduled` task that fires every 5 seconds.
2. Each invocation stamps a `correlationId` (UUID) into the MDC and emits several log events at `INFO`, `WARN`, and
   `DEBUG` levels using `StructuredArguments`.
3. **Logback** writes each event as a single-line JSON object to `./logs/app.log.json`.
4. **Splunk's `monitor://` input** (configured via `docker/splunk/default.yml`) tails that file and indexes each line as
   a separate event.
5. Search, correlate, and explore in **SplunkWeb** at `http://localhost:8000`.

---

## Project Structure

```
splunk-spring-boot/
├── docker/splunk/default.yml          # Splunk provisioning (inputs.conf injection)
├── logs/                              # Shared volume: app writes, Splunk reads
├── scripts/
│   ├── start.sh                       # Build + start
│   ├── stop.sh                        # Graceful stop (data preserved)
│   └── destroy.sh                     # Stop + remove volumes (destructive)
├── src/main/java/.../
│   ├── SplunkSpringBootApplication.java
│   └── LogGeneratorScheduler.java     # Scheduler: MDC + StructuredArguments
├── src/main/resources/
│   ├── application.yml
│   └── logback-spring.xml             # Dual appender: Console + JSON file
├── docker-compose.yml
└── pom.xml
```

---

## Ports

| Port   | Service                                         |
|--------|-------------------------------------------------|
| `8000` | SplunkWeb UI                                    |
| `8089` | Splunk Management REST API                      |
| `8080` | Spring Boot (Actuator: `:8080/actuator/health`) |

---

## Splunk 10.x Notes

- `docker-compose.yml` defaults to `splunk/splunk:10.0.0`.
- Splunk 10.x requires both license acceptance flags:
   - `SPLUNK_START_ARGS=--accept-license`
   - `SPLUNK_GENERAL_TERMS=--accept-sgt-current-at-splunk-com`
- If your local environment cannot start 10.x (for example due to image entitlement or local runtime constraints),
   set a fallback image tag before starting:

```bash
SPLUNK_IMAGE=splunk/splunk:9.4.2 ./scripts/start.sh
```

---

## Useful Splunk Searches

```
# All events
index=main sourcetype=_json | head 50

# Correlate by ID
index=main sourcetype=_json correlationId="<paste-uuid-here>"

# Warnings only
index=main sourcetype=_json level=WARN | table _time, message, correlationId, taskName

# Events per task
index=main sourcetype=_json | stats count by taskName, level
```

---

## Lifecycle Commands

```bash
./scripts/start.sh    # Build + start Splunk + run app
./scripts/stop.sh     # Stop containers (index data preserved)
./scripts/destroy.sh  # Remove containers and volumes (destructive — prompts)
```

---

## Default Credentials

| Service   | Username | Password      |
|-----------|----------|---------------|
| SplunkWeb | `admin`  | `changeme123` |

> Change the password via **Settings → Users** in SplunkWeb, or update `SPLUNK_PASSWORD` in `docker-compose.yml` before
> first start.

---

## Splunk Developer License

Splunk Enterprise runs under the free Developer License which allows up to **500 MB of data indexed per day** — more
than enough for local development and learning.

---

See [ARCHITECTURE.md](ARCHITECTURE.md) for a deep-dive into the data flow, Splunk concepts, Logback configuration, and a
comprehensive SPL query guide.
