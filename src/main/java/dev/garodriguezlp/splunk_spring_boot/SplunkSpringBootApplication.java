package dev.garodriguezlp.splunk_spring_boot;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@SpringBootApplication
@EnableScheduling
public class SplunkSpringBootApplication {

	public static void main(String[] args) {
		SpringApplication.run(SplunkSpringBootApplication.class, args);
	}

}
