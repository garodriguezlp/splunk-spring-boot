package dev.garodriguezlp.splunk_spring_boot;

import net.logstash.logback.argument.StructuredArguments;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.util.UUID;

@Component
public class LogGeneratorScheduler {

    private static final Logger log = LoggerFactory.getLogger(LogGeneratorScheduler.class);

    private static final String[] TASK_NAMES = {"heartbeat", "metrics-flush", "cache-refresh", "health-check"};
    private int tickCount = 0;

    @Scheduled(fixedRate = 5000)
    public void generateLogs() {
        String correlationId = UUID.randomUUID().toString();
        MDC.put("correlationId", correlationId);
        MDC.put("component", "scheduler");

        try {
            String taskName = TASK_NAMES[tickCount % TASK_NAMES.length];
            tickCount++;

            log.info("Scheduled task started",
                    StructuredArguments.kv("taskName", taskName),
                    StructuredArguments.kv("tick", tickCount));

            simulateWork(taskName);

            log.info("Scheduled task completed successfully",
                    StructuredArguments.kv("taskName", taskName),
                    StructuredArguments.kv("tick", tickCount),
                    StructuredArguments.kv("durationMs", (long) (Math.random() * 200 + 50)));

            if (tickCount % 3 == 0) {
                log.warn("Simulated latency spike detected",
                        StructuredArguments.kv("taskName", taskName),
                        StructuredArguments.kv("thresholdMs", 150),
                        StructuredArguments.kv("actualMs", 180 + tickCount));
            }

            if (tickCount % 7 == 0) {
                log.debug("Internal debug checkpoint",
                        StructuredArguments.kv("taskName", taskName),
                        StructuredArguments.kv("memoryUsedMb", Runtime.getRuntime().totalMemory() / 1024 / 1024));
            }

        } catch (Exception e) {
            log.error("Scheduled task failed unexpectedly",
                    StructuredArguments.kv("errorClass", e.getClass().getSimpleName()),
                    e);
        } finally {
            MDC.clear();
        }
    }

    private void simulateWork(String taskName) {
        log.debug("Executing task logic",
                StructuredArguments.kv("taskName", taskName),
                StructuredArguments.kv("status", "in-progress"));
    }
}
