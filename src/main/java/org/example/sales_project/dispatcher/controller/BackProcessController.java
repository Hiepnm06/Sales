package org.example.sales_project.dispatcher.controller;

import jakarta.servlet.http.HttpSession;
import org.example.sales_project.dispatcher.dto.BackProcessRequest;
import org.example.sales_project.dispatcher.dto.BackProcessResponse;
import org.example.sales_project.dispatcher.service.BackProcessService;
import org.example.sales_project.web.SessionAuthService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.UUID;

@RestController
@RequestMapping("/backProcess")
public class BackProcessController {

    private static final Logger log = LoggerFactory.getLogger(BackProcessController.class);

    private final BackProcessService backProcessService;
    private final SessionAuthService auth;

    public BackProcessController(BackProcessService backProcessService, SessionAuthService auth) {
        this.backProcessService = backProcessService;
        this.auth = auth;
    }

    @PostMapping
    public ResponseEntity<BackProcessResponse> handleBackProcess(
            @RequestBody BackProcessRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken
    ) {
        String txId = UUID.randomUUID().toString();
        MDC.put("traceId", txId);

        try {
            auth.verifyCsrf(session, csrfToken);
            Long actorId = auth.requireUserId(session);

            String cmd = request != null ? request.getCmd() : "null";
            log.info("Request: cmd={}, actorId={}", cmd, actorId);

            BackProcessResponse response = backProcessService.executeCommand(request, actorId, txId);
            log.info("Response: cmd={}, txId={}, iRc={}", cmd, txId, response.getiRc());

            return ResponseEntity.ok(response);
        } finally {
            MDC.remove("traceId");
        }
    }
}
