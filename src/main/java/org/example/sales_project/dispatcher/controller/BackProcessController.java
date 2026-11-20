package org.example.sales_project.dispatcher.controller;

import org.example.sales_project.dispatcher.dto.BackProcessRequest;
import org.example.sales_project.dispatcher.dto.BackProcessResponse;
import org.example.sales_project.dispatcher.service.BackProcessService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import tools.jackson.databind.json.JsonMapper;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.UUID;

@RestController
@RequestMapping("/backProcess")
public class BackProcessController {

    private static final Logger log = LoggerFactory.getLogger(BackProcessController.class);

    private final BackProcessService backProcessService;
    private final JsonMapper jsonMapper = JsonMapper.builder().build();

    public BackProcessController(BackProcessService backProcessService) {
        this.backProcessService = backProcessService;
    }

    @PostMapping
    public ResponseEntity<BackProcessResponse> handleBackProcess(
            @RequestBody BackProcessRequest request,
            @RequestHeader(value = "X-Actor-Id", required = false) Long actorIdHeader,
            @RequestHeader(value = "X-User-Id", required = false) Long userIdHeader
    ) {
        String txId = UUID.randomUUID().toString();
        MDC.put("traceId", txId);

        try {
            Long actorId = actorIdHeader != null ? actorIdHeader : (userIdHeader != null ? userIdHeader : 1L);

            String cmd = request != null ? request.getCmd() : "null";
            String dataJson = "{}";
            if (request != null && request.getData() != null) {
                try {
                    dataJson = jsonMapper.writeValueAsString(request.getData());
                } catch (Exception ignored) {
                    dataJson = String.valueOf(request.getData());
                }
            }

            // Ghi log Request: cmd=..., actorId=..., data={...}
            log.info("Request: cmd={}, actorId={}, data={}", cmd, actorId, dataJson);

            BackProcessResponse response = backProcessService.executeCommand(request, actorId, txId);

            // Ghi log Response dạng JSON
            String responseJson;
            try {
                responseJson = jsonMapper.writeValueAsString(response);
            } catch (Exception ignored) {
                responseJson = response.toString();
            }
            log.info("Response: {}", responseJson);

            return ResponseEntity.ok(response);
        } finally {
            MDC.remove("traceId");
        }
    }
}
