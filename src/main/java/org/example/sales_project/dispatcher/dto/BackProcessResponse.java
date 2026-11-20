package org.example.sales_project.dispatcher.dto;

import com.fasterxml.jackson.annotation.JsonProperty;
import com.fasterxml.jackson.annotation.JsonProperty;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

public class BackProcessResponse {

    @JsonProperty("iRc")
    private int iRc;

    @JsonProperty("sRs")
    private String sRs;

    @JsonProperty("txId")
    private String txId;

    @JsonProperty("data")
    private List<Map<String, Object>> data;

    public BackProcessResponse() {
        this.data = new ArrayList<>();
    }

    public BackProcessResponse(int iRc, String sRs, String txId, List<Map<String, Object>> data) {
        this.iRc = iRc;
        this.sRs = sRs;
        this.txId = txId;
        this.data = data != null ? data : new ArrayList<>();
    }

    public static BackProcessResponse success(String txId, List<Map<String, Object>> data) {
        return new BackProcessResponse(1, "OK", txId, data);
    }

    public static BackProcessResponse error(String txId, String message) {
        return new BackProcessResponse(-1, message, txId, new ArrayList<>());
    }

    @JsonProperty("iRc")
    public int getiRc() {
        return iRc;
    }

    @JsonProperty("iRc")
    public void setiRc(int iRc) {
        this.iRc = iRc;
    }

    @JsonProperty("sRs")
    public String getsRs() {
        return sRs;
    }

    @JsonProperty("sRs")
    public void setsRs(String sRs) {
        this.sRs = sRs;
    }

    public String getTxId() {
        return txId;
    }

    public void setTxId(String txId) {
        this.txId = txId;
    }

    public List<Map<String, Object>> getData() {
        return data;
    }

    public void setData(List<Map<String, Object>> data) {
        this.data = data;
    }
}
