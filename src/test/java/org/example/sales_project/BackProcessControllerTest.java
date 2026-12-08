package org.example.sales_project;

import org.example.sales_project.dispatcher.dto.BackProcessRequest;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.mock.web.MockHttpSession;
import org.springframework.web.context.WebApplicationContext;
import org.example.sales_project.web.SessionAuthService;

import static org.hamcrest.Matchers.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
class BackProcessControllerTest {

    @Autowired
    private WebApplicationContext context;

    private MockMvc mockMvc;

    @BeforeEach
    void setUp() {
        mockMvc = MockMvcBuilders.webAppContextSetup(context).build();
    }

    @Test
    void testProposePriceSuccess() throws Exception {
        String jsonPayload = """
            {
              "cmd": "product_price__propose",
              "data": {
                "product_id": 1,
                "unit_price_vnd": 350000,
                "valid_from": "2026-11-21T00:00:00Z"
              }
            }
            """;

        mockMvc.perform(post("/backProcess")
                .contentType(MediaType.APPLICATION_JSON)
                .content(jsonPayload)
                .header("X-CSRF-TOKEN", "csrf-test")
                .session(authenticatedSession()))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.iRc").value(1))
                .andExpect(jsonPath("$.sRs").value("OK"))
                .andExpect(jsonPath("$.txId").isNotEmpty())
                .andExpect(jsonPath("$.data", hasSize(greaterThanOrEqualTo(1))))
                .andExpect(jsonPath("$.data[0].product_price_id").isNotEmpty());
    }

    @Test
    void testUnknownCommandReturnsError() throws Exception {
        String jsonPayload = """
            {
              "cmd": "non_existing_cmd",
              "data": {}
            }
            """;

        mockMvc.perform(post("/backProcess")
                .contentType(MediaType.APPLICATION_JSON)
                .content(jsonPayload)
                .header("X-CSRF-TOKEN", "csrf-test")
                .session(authenticatedSession()))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.iRc").value(-1))
                .andExpect(jsonPath("$.txId").isNotEmpty())
                .andExpect(jsonPath("$.sRs").isNotEmpty());
    }

    @Test
    void testMissingCommandReturnsError() throws Exception {
        String jsonPayload = """
            {
              "data": {}
            }
            """;

        mockMvc.perform(post("/backProcess")
                .contentType(MediaType.APPLICATION_JSON)
                .content(jsonPayload)
                .header("X-CSRF-TOKEN", "csrf-test")
                .session(authenticatedSession()))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.iRc").value(-1))
                .andExpect(jsonPath("$.sRs").value(containsString("Missing 'cmd'")));
    }

    @Test
    void testActorHeadersCannotAuthenticateRequest() throws Exception {
        MockHttpSession anonymousSession = new MockHttpSession();
        anonymousSession.setAttribute(SessionAuthService.CSRF_SESSION_ATTRIBUTE, "csrf-test");
        mockMvc.perform(post("/backProcess")
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"cmd\":\"non_existing_cmd\",\"data\":{}}")
                .header("X-Actor-Id", 1)
                .header("X-User-Id", 1)
                .header("X-CSRF-TOKEN", "csrf-test")
                .session(anonymousSession))
                .andExpect(status().isUnauthorized());
    }

    private MockHttpSession authenticatedSession() {
        MockHttpSession session = new MockHttpSession();
        session.setAttribute(SessionAuthService.USER_ID_ATTRIBUTE, 1L);
        session.setAttribute(SessionAuthService.CSRF_SESSION_ATTRIBUTE, "csrf-test");
        return session;
    }
}
