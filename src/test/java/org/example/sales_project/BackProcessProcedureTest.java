package org.example.sales_project;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;

import javax.sql.DataSource;
import java.sql.*;
import java.util.*;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
class BackProcessProcedureTest {

    @Autowired
    private DataSource dataSource;

    @Test
    void testCallSalesProcessCommandWithCursor() throws Exception {
        try (Connection conn = dataSource.getConnection()) {
            conn.setAutoCommit(false);
            String cursorName = "test_cursor_" + System.currentTimeMillis();

            // Calling procedure CALL sales.sales_process_command(cmd, json_input, actor_id, cursor)
            try (CallableStatement cs = conn.prepareCall("CALL sales.sales_process_command(?, ?::jsonb, ?, ?::refcursor)")) {
                cs.setString(1, "product_price__propose");
                cs.setString(2, "{\"product_id\": 1, \"unit_price_vnd\": 200000, \"valid_from\": \"2026-11-20T00:00:00Z\"}");
                cs.setLong(3, 1L);
                cs.setString(4, cursorName);
                cs.registerOutParameter(4, Types.REF_CURSOR);

                cs.execute();

                // Get cursor result set
                try (ResultSet rs = (ResultSet) cs.getObject(4)) {
                    assertNotNull(rs, "ResultSet from cursor should not be null");
                    List<Map<String, Object>> rows = new ArrayList<>();
                    ResultSetMetaData md = rs.getMetaData();
                    int columns = md.getColumnCount();
                    while (rs.next()) {
                        Map<String, Object> row = new LinkedHashMap<>();
                        for (int i = 1; i <= columns; i++) {
                            row.put(md.getColumnLabel(i), rs.getObject(i));
                        }
                        rows.add(row);
                    }
                    assertFalse(rows.isEmpty(), "Rows should not be empty");
                    System.out.println("Fetched rows: " + rows);
                }
            } finally {
                conn.rollback();
            }
        }
    }
}
