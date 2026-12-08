package org.example.sales_project.web;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpSession;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

import java.util.Map;

@RestController
@RequestMapping("/api/auth")
public class AuthController {
    private final SessionAuthService auth;

    public AuthController(SessionAuthService auth) {
        this.auth = auth;
    }

    @GetMapping("/csrf")
    public Map<String, String> csrf(HttpSession session) {
        return Map.of("token", auth.csrfToken(session));
    }

    @PostMapping("/register")
    public Map<String, Object> register(
            @RequestBody RegistrationRequest request,
            HttpServletRequest servletRequest,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        HttpSession session = servletRequest.getSession();
        auth.verifyCsrf(session, csrfToken);
        if (request == null) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Thông tin đăng ký là bắt buộc.");
        }
        long userId = auth.register(request.email(), request.password(), request.displayName(), request.phone());
        servletRequest.changeSessionId();
        session.setAttribute(SessionAuthService.USER_ID_ATTRIBUTE, userId);
        return auth.currentUser(session);
    }

    @PostMapping("/login")
    public Map<String, Object> login(
            @RequestBody LoginRequest request,
            HttpServletRequest servletRequest,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        HttpSession session = servletRequest.getSession();
        auth.verifyCsrf(session, csrfToken);
        if (request == null) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Vui lòng nhập email và mật khẩu.");
        }
        Map<String, Object> user = auth.authenticate(request.email(), request.password());
        servletRequest.changeSessionId();
        session.setAttribute(SessionAuthService.USER_ID_ATTRIBUTE, ((Number) user.get("user_id")).longValue());
        return auth.currentUser(session);
    }

    @PostMapping("/logout")
    public Map<String, String> logout(
            HttpServletRequest request,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        HttpSession session = request.getSession(false);
        if (session != null) {
            auth.verifyCsrf(session, csrfToken);
            session.invalidate();
        }
        return Map.of("message", "Đã đăng xuất.");
    }

    @GetMapping("/me")
    public Map<String, Object> me(HttpSession session) {
        return auth.currentUser(session);
    }

    public record LoginRequest(String email, String password) {}
    public record RegistrationRequest(String email, String password, String displayName, String phone) {}
}
