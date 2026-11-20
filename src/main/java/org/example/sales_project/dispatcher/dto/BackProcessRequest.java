package org.example.sales_project.dispatcher.dto;

import tools.jackson.databind.JsonNode;

public class BackProcessRequest {
    private String cmd;
    private JsonNode data;

    public BackProcessRequest() {
    }

    public BackProcessRequest(String cmd, JsonNode data) {
        this.cmd = cmd;
        this.data = data;
    }

    public String getCmd() {
        return cmd;
    }

    public void setCmd(String cmd) {
        this.cmd = cmd;
    }

    public JsonNode getData() {
        return data;
    }

    public void setData(JsonNode data) {
        this.data = data;
    }
}
