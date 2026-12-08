package org.example.sales_project.dispatcher.service;

import tools.jackson.databind.json.JsonMapper;
import org.example.sales_project.dispatcher.dto.BackProcessRequest;
import org.example.sales_project.dispatcher.dto.BackProcessResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;

import javax.sql.DataSource;
import java.sql.*;
import java.util.*;

@Service
public class BackProcessService {

    private static final Logger log = LoggerFactory.getLogger(BackProcessService.class);

    private final DataSource dataSource;
    private final JsonMapper objectMapper;

    public BackProcessService(DataSource dataSource) {
        this.dataSource = dataSource;
        this.objectMapper = JsonMapper.builder().build();
    }

    public BackProcessResponse executeCommand(BackProcessRequest request, Long actorId) {
        return executeCommand(request, actorId, UUID.randomUUID().toString());
    }

    public BackProcessResponse executeCommand(BackProcessRequest request, Long actorId, String txId) {
        if (txId == null || txId.trim().isEmpty()) {
            txId = UUID.randomUUID().toString();
        }

        if (request == null || request.getCmd() == null || request.getCmd().trim().isEmpty()) {
            return BackProcessResponse.error(txId, "Missing 'cmd' in request payload");
        }

        String cmd = request.getCmd().trim();
        if (actorId == null) {
            return BackProcessResponse.error(txId, "Cần đăng nhập để thực hiện lệnh.");
        }

        String jsonInput = "{}";
        if (request.getData() != null && !request.getData().isNull()) {
            try {
                jsonInput = objectMapper.writeValueAsString(request.getData());
            } catch (Exception e) {
                log.error("[{}] Error serializing request data to JSON string", txId, e);
                return BackProcessResponse.error(txId, "Invalid JSON data: " + e.getMessage());
            }
        }

        return executeSerializedCommand(cmd, jsonInput, actorId, txId);
    }

    public BackProcessResponse executeCommand(String command, Map<String, Object> data, long actorId) {
        String txId = UUID.randomUUID().toString();
        if (command == null || command.isBlank()) {
            return BackProcessResponse.error(txId, "Thiếu tên lệnh.");
        }
        try {
            return executeSerializedCommand(command.trim(), objectMapper.writeValueAsString(data), actorId, txId);
        } catch (Exception exception) {
            log.error("[{}] Error serializing command data", txId, exception);
            return BackProcessResponse.error(txId, "Dữ liệu yêu cầu không hợp lệ.");
        }
    }

    private BackProcessResponse executeSerializedCommand(String cmd, String jsonInput, long actorId, String txId) {
        String cursorName = "spc_cur_" + UUID.randomUUID().toString().replace("-", "");
        String sql = "CALL sales.sales_process_command(?, ?::jsonb, ?, ?::refcursor)";

        try (Connection conn = dataSource.getConnection()) {
            conn.setAutoCommit(false);
            try (CallableStatement cs = conn.prepareCall(sql)) {
                cs.setString(1, cmd);
                cs.setString(2, jsonInput);
                cs.setLong(3, actorId);
                cs.setString(4, cursorName);
                cs.registerOutParameter(4, Types.REF_CURSOR);

                cs.execute();

                List<Map<String, Object>> resultRows = new ArrayList<>();
                try (ResultSet rs = (ResultSet) cs.getObject(4)) {
                    if (rs != null) {
                        ResultSetMetaData md = rs.getMetaData();
                        int columnCount = md.getColumnCount();
                        while (rs.next()) {
                            Map<String, Object> row = new LinkedHashMap<>();
                            for (int i = 1; i <= columnCount; i++) {
                                row.put(md.getColumnLabel(i), rs.getObject(i));
                            }
                            resultRows.add(row);
                        }
                    }
                }

                conn.commit();
                log.info("[{}] Command '{}' executed successfully. Rows returned: {}", txId, cmd, resultRows.size());
                return BackProcessResponse.success(txId, resultRows);

            } catch (SQLException e) {
                conn.rollback();
                log.warn("[{}] Command '{}' failed with SQL error [{}]: {}", txId, cmd, e.getSQLState(), e.getMessage());
                return BackProcessResponse.error(txId, cleanSqlErrorMessage(e.getMessage()));
            } catch (Exception e) {
                conn.rollback();
                log.error("[{}] Command '{}' failed with unexpected error", txId, cmd, e);
                return BackProcessResponse.error(txId, e.getMessage());
            }
        } catch (SQLException e) {
            log.error("[{}] Database connection error", txId, e);
            return BackProcessResponse.error(txId, "Database error: " + e.getMessage());
        }
    }

    private String cleanSqlErrorMessage(String rawMessage) {
        if (rawMessage == null) return "Unknown database error";
        // Remove trailing context/hints if present
        int whereIdx = rawMessage.indexOf("\n  Where: PL/pgSQL function");
        if (whereIdx != -1) {
            rawMessage = rawMessage.substring(0, whereIdx);
        }
        if (rawMessage.startsWith("ERROR: ")) {
            rawMessage = rawMessage.substring(7);
        }
        return rawMessage.trim();
    }
}
