package org.example.sales_project.listener;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.web.server.context.WebServerInitializedEvent;
import org.springframework.context.event.EventListener;
import org.springframework.stereotype.Component;

import javax.sql.DataSource;
import java.sql.Connection;

@Component
public class ApplicationStartupListener {

    private static final Logger log = LoggerFactory.getLogger(ApplicationStartupListener.class);

    private final DataSource dataSource;

    public ApplicationStartupListener(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    @EventListener
    public void onApplicationReady(WebServerInitializedEvent event) {
        int port = event.getWebServer().getPort();

        boolean dbConnected = false;
        try (Connection conn = dataSource.getConnection()) {
            dbConnected = conn.isValid(2);
        } catch (Exception e) {
            log.error("Lỗi kiểm tra kết nối CSDL: {}", e.getMessage());
        }

        if (dbConnected) {
            log.info("đã kết nối, đang lắng nghe ở port: {}", port);
        } else {
            log.warn("CSDL chưa sẵn sàng, ứng dụng đang lắng nghe ở port: {}", port);
        }
    }
}
