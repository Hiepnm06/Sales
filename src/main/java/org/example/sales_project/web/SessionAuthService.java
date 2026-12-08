package org.example.sales_project.web;

import jakarta.servlet.http.HttpSession;
import org.springframework.dao.EmptyResultDataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.security.SecureRandom;
import java.util.Base64;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

import static org.springframework.http.HttpStatus.FORBIDDEN;
import static org.springframework.http.HttpStatus.UNAUTHORIZED;

@Service
public class SessionAuthService {
    public static final String USER_ID_ATTRIBUTE = "sales.userId";
    public static final String CSRF_SESSION_ATTRIBUTE = "sales.csrfToken";
    private static final SecureRandom RANDOM = new SecureRandom();

    private final JdbcTemplate jdbc;
    private final BCryptPasswordEncoder passwordEncoder = new BCryptPasswordEncoder();

    public SessionAuthService(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public String csrfToken(HttpSession session) {
        String token = (String) session.getAttribute(CSRF_SESSION_ATTRIBUTE);
        if (token == null) {
            byte[] bytes = new byte[32];
            RANDOM.nextBytes(bytes);
            token = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
            session.setAttribute(CSRF_SESSION_ATTRIBUTE, token);
        }
        return token;
    }

    public void verifyCsrf(HttpSession session, String token) {
        String expected = (String) session.getAttribute(CSRF_SESSION_ATTRIBUTE);
        if (expected == null || token == null || !java.security.MessageDigest.isEqual(
                expected.getBytes(java.nio.charset.StandardCharsets.UTF_8),
                token.getBytes(java.nio.charset.StandardCharsets.UTF_8))) {
            throw new ResponseStatusException(FORBIDDEN, "Mã bảo vệ phiên không hợp lệ hoặc đã hết hạn.");
        }
    }

    @Transactional
    public long register(String email, String password, String displayName, String phone) {
        String normalizedEmail = validateIdentity(email, password, displayName);
        if (phone == null || phone.isBlank() || phone.length() > 40) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.BAD_REQUEST, "Vui lòng nhập số điện thoại hợp lệ.");
        }
        Long userId = createUser(normalizedEmail, password, displayName.trim());
        Long roleId = jdbc.queryForObject(
                "SELECT role_id FROM sales.auth_roles WHERE role_code = 'CUSTOMER'", Long.class);
        jdbc.update("INSERT INTO sales.auth_user_roles (user_id, role_id) VALUES (?, ?)", userId, roleId);
        jdbc.update("""
                INSERT INTO sales.customers (user_id, full_name, email, phone)
                VALUES (?, ?, ?, ?)
                """, userId, displayName.trim(), normalizedEmail, phone.trim());
        return userId;
    }

    @Transactional
    public long registerStaff(String email, String password, String displayName, String roleCode) {
        String normalizedEmail = validateIdentity(email, password, displayName);
        if (roleCode == null || !Set.of("SALES", "WAREHOUSE", "MANAGER").contains(roleCode)) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.BAD_REQUEST, "Vai trò nhân viên không hợp lệ.");
        }
        Long userId = createUser(normalizedEmail, password, displayName.trim());
        Long roleId = jdbc.queryForObject(
                "SELECT role_id FROM sales.auth_roles WHERE role_code = ?", Long.class, roleCode);
        jdbc.update("INSERT INTO sales.auth_user_roles (user_id, role_id) VALUES (?, ?)", userId, roleId);
        return userId;
    }

    public Map<String, Object> authenticate(String email, String password) {
        String normalizedEmail = email == null ? "" : email.trim().toLowerCase(Locale.ROOT);
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT user_id, email, display_name, password_hash, is_active
                FROM sales.auth_users
                WHERE lower(email) = ?
                """, normalizedEmail);
        if (rows.isEmpty()) {
            throw invalidCredentials();
        }
        Map<String, Object> user = rows.get(0);
        String hash = (String) user.get("password_hash");
        if (!Boolean.TRUE.equals(user.get("is_active")) || hash == null
                || !hash.startsWith("$2") || password == null || !passwordEncoder.matches(password, hash)) {
            throw invalidCredentials();
        }
        return user(user.get("user_id"));
    }

    public Map<String, Object> currentUser(HttpSession session) {
        Long userId = currentUserId(session);
        return user(userId);
    }

    public long requireUserId(HttpSession session) {
        return currentUserId(session);
    }

    public Set<String> roles(HttpSession session) {
        List<String> assignedRoles = jdbc.queryForList("""
                SELECT r.role_code
                FROM sales.auth_user_roles ur
                JOIN sales.auth_roles r ON r.role_id = ur.role_id
                JOIN sales.auth_users u ON u.user_id = ur.user_id
                WHERE ur.user_id = ? AND u.is_active
                ORDER BY r.role_code
                """, String.class, currentUserId(session));
        return new LinkedHashSet<>(assignedRoles);
    }

    public void requireAnyRole(HttpSession session, String... allowedRoles) {
        Set<String> roles = roles(session);
        for (String role : allowedRoles) {
            if (roles.contains(role)) {
                return;
            }
        }
        throw new ResponseStatusException(FORBIDDEN, "Tài khoản không có quyền thực hiện thao tác này.");
    }

    public Long customerId(long userId) {
        try {
            return jdbc.queryForObject(
                    "SELECT customer_id FROM sales.customers WHERE user_id = ? AND is_active",
                    Long.class, userId);
        } catch (EmptyResultDataAccessException exception) {
            return null;
        }
    }

    private long currentUserId(HttpSession session) {
        Object value = session.getAttribute(USER_ID_ATTRIBUTE);
        if (!(value instanceof Long userId)) {
            throw new ResponseStatusException(UNAUTHORIZED, "Vui lòng đăng nhập để tiếp tục.");
        }
        try {
            Boolean active = jdbc.queryForObject(
                    "SELECT is_active FROM sales.auth_users WHERE user_id = ?", Boolean.class, userId);
            if (!Boolean.TRUE.equals(active)) {
                session.invalidate();
                throw new ResponseStatusException(UNAUTHORIZED, "Tài khoản đã bị vô hiệu hóa.");
            }
        } catch (EmptyResultDataAccessException exception) {
            session.invalidate();
            throw new ResponseStatusException(UNAUTHORIZED, "Tài khoản không tồn tại.");
        }
        return userId;
    }

    private Map<String, Object> user(Object userId) {
        Map<String, Object> result = jdbc.queryForMap("""
                SELECT user_id, email, display_name
                FROM sales.auth_users
                WHERE user_id = ? AND is_active
                """, userId);
        result.put("roles", jdbc.queryForList("""
                SELECT r.role_code
                FROM sales.auth_user_roles ur
                JOIN sales.auth_roles r ON r.role_id = ur.role_id
                WHERE ur.user_id = ?
                ORDER BY r.role_code
                """, String.class, userId));
        result.put("customer_id", customerId(((Number) userId).longValue()));
        return result;
    }

    private ResponseStatusException invalidCredentials() {
        return new ResponseStatusException(UNAUTHORIZED, "Email hoặc mật khẩu không đúng.");
    }

    private String validateIdentity(String email, String password, String displayName) {
        String normalizedEmail = email == null ? "" : email.trim().toLowerCase(Locale.ROOT);
        String name = displayName == null ? "" : displayName.trim();
        if (!normalizedEmail.matches("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$")) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.BAD_REQUEST, "Email không hợp lệ.");
        }
        if (password == null || password.length() < 10 || password.length() > 72) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.BAD_REQUEST, "Mật khẩu phải có từ 10 đến 72 ký tự.");
        }
        if (name.isBlank() || name.length() > 200) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.BAD_REQUEST, "Vui lòng nhập họ tên hợp lệ.");
        }
        return normalizedEmail;
    }

    private Long createUser(String email, String password, String displayName) {
        if (!jdbc.queryForList("SELECT 1 FROM sales.auth_users WHERE lower(email) = ?", Integer.class, email).isEmpty()) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.CONFLICT, "Email này đã được đăng ký.");
        }
        try {
            return jdbc.queryForObject("""
                    INSERT INTO sales.auth_users (email, password_hash, display_name)
                    VALUES (?, ?, ?)
                    RETURNING user_id
                    """, Long.class, email, passwordEncoder.encode(password), displayName);
        } catch (org.springframework.dao.DuplicateKeyException exception) {
            throw new ResponseStatusException(
                    org.springframework.http.HttpStatus.CONFLICT, "Email này đã được đăng ký.", exception);
        }
    }
}
