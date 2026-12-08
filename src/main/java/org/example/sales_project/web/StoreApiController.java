package org.example.sales_project.web;

import jakarta.servlet.http.HttpSession;
import org.example.sales_project.dispatcher.dto.BackProcessResponse;
import org.example.sales_project.dispatcher.service.BackProcessService;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

import static org.springframework.http.HttpStatus.BAD_REQUEST;
import static org.springframework.http.HttpStatus.CONFLICT;
import static org.springframework.http.HttpStatus.FORBIDDEN;

@RestController
@RequestMapping("/api")
public class StoreApiController {
    private final JdbcTemplate jdbc;
    private final SessionAuthService auth;
    private final BackProcessService commands;

    public StoreApiController(JdbcTemplate jdbc, SessionAuthService auth, BackProcessService commands) {
        this.jdbc = jdbc;
        this.auth = auth;
        this.commands = commands;
    }

    @GetMapping("/products")
    public List<Map<String, Object>> products() {
        return jdbc.queryForList("""
                SELECT p.product_id, p.sku, p.product_name, p.unit_code,
                       c.category_name,
                       price.unit_price_vnd,
                       COALESCE(stock.available_qty, 0) AS available_qty
                FROM sales.products p
                LEFT JOIN sales.products_categories c ON c.category_id = p.category_id
                LEFT JOIN LATERAL (
                    SELECT pp.unit_price_vnd
                    FROM sales.products_prices pp
                    WHERE pp.product_id = p.product_id
                      AND pp.approval_status = 'APPROVED'
                      AND pp.valid_from <= CURRENT_TIMESTAMP
                      AND (pp.valid_to IS NULL OR pp.valid_to > CURRENT_TIMESTAMP)
                    ORDER BY pp.valid_from DESC, pp.product_price_id DESC
                    LIMIT 1
                ) price ON TRUE
                LEFT JOIN LATERAL (
                    SELECT SUM(ib.on_hand_qty - ib.reserved_qty) AS available_qty
                    FROM sales.inventory_balances ib
                    JOIN sales.locations l ON l.location_id = ib.location_id
                    WHERE ib.product_id = p.product_id AND l.is_active AND l.can_hold_stock
                ) stock ON TRUE
                WHERE p.is_active
                ORDER BY c.category_name NULLS LAST, p.product_name
                """);
    }

    @GetMapping("/orders")
    public List<Map<String, Object>> orders(HttpSession session) {
        long userId = auth.requireUserId(session);
        auth.requireAnyRole(session, "CUSTOMER", "ADMIN", "MANAGER", "SALES", "WAREHOUSE");
        if (hasRole(session, "ADMIN", "MANAGER", "SALES", "WAREHOUSE")) {
            return jdbc.queryForList("""
                    SELECT o.order_id, o.order_number, o.channel, o.order_status,
                           o.payment_status, o.estimated_total_vnd, o.opened_at,
                           o.customer_name_snapshot, o.customer_email_snapshot,
                           c.full_name AS customer_name, c.email AS customer_email
                    FROM sales.sales_orders o
                    LEFT JOIN sales.customers c ON c.customer_id = o.customer_id
                    ORDER BY o.opened_at DESC
                    LIMIT 200
                    """);
        }

        Long customerId = auth.customerId(userId);
        if (customerId == null) {
            throw new ResponseStatusException(FORBIDDEN, "Tài khoản không gắn với hồ sơ khách hàng.");
        }
        return jdbc.queryForList("""
                SELECT order_id, order_number, channel, order_status,
                       payment_status, estimated_total_vnd, opened_at
                FROM sales.sales_orders
                WHERE customer_id = ?
                ORDER BY opened_at DESC
                LIMIT 100
                """, customerId);
    }

    @GetMapping("/staff")
    public List<Map<String, Object>> staff(HttpSession session) {
        auth.requireAnyRole(session, "ADMIN");
        return jdbc.queryForList("""
                SELECT u.user_id, u.email, u.display_name, u.is_active,
                       string_agg(r.role_code, ', ' ORDER BY r.role_code) AS roles
                FROM sales.auth_users u
                JOIN sales.auth_user_roles ur ON ur.user_id = u.user_id
                JOIN sales.auth_roles r ON r.role_id = ur.role_id
                WHERE r.role_code IN ('ADMIN', 'MANAGER', 'SALES', 'WAREHOUSE')
                GROUP BY u.user_id
                ORDER BY u.display_name
                """);
    }

    @PostMapping("/staff")
    public Map<String, Object> createStaff(
            @RequestBody StaffRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN");
        if (request == null) {
            throw new ResponseStatusException(BAD_REQUEST, "Thông tin nhân viên là bắt buộc.");
        }
        long userId = auth.registerStaff(request.email(), request.password(), request.displayName(), request.roleCode());
        return jdbc.queryForMap("""
                SELECT u.user_id, u.email, u.display_name, u.is_active, r.role_code
                FROM sales.auth_users u
                JOIN sales.auth_user_roles ur ON ur.user_id = u.user_id
                JOIN sales.auth_roles r ON r.role_id = ur.role_id
                WHERE u.user_id = ?
                """, userId);
    }

    @GetMapping("/orders/{orderId}")
    public Map<String, Object> orderDetails(@PathVariable long orderId, HttpSession session) {
        long userId = auth.requireUserId(session);
        auth.requireAnyRole(session, "CUSTOMER", "ADMIN", "MANAGER", "SALES", "WAREHOUSE");
        Map<String, Object> order = order(orderId);
        ensureOrderAccess(order, userId, session);
        order.put("items", jdbc.queryForList("""
                SELECT oi.order_item_id, oi.product_id, oi.sku_snapshot, oi.product_name_snapshot,
                       oi.unit_code_snapshot, oi.quantity, oi.unit_price_vnd, oi.line_net_vnd,
                       COALESCE((
                           SELECT SUM(fi.quantity)
                           FROM sales.fulfillments_items fi
                           JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
                           WHERE fi.order_item_id = oi.order_item_id
                             AND f.fulfillment_status <> 'CANCELLED'
                       ), 0) AS fulfilled_qty
                FROM sales.sales_order_items oi
                WHERE oi.order_id = ?
                ORDER BY oi.order_item_id
                """, orderId));
        order.put("fulfillments", jdbc.queryForList("""
                SELECT f.fulfillment_id, f.location_id, l.location_name, f.fulfillment_type,
                       f.fulfillment_status, f.tracking_number, f.dispatched_at, f.delivered_at
                FROM sales.fulfillments f
                JOIN sales.locations l ON l.location_id = f.location_id
                WHERE f.order_id = ?
                ORDER BY f.dispatched_at DESC
                """, orderId));
        return order;
    }

    @PostMapping("/orders")
    public Map<String, Object> createOrder(
            @RequestBody CreateOrderRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        long userId = auth.requireUserId(session);
        auth.requireAnyRole(session, "CUSTOMER");
        Long customerId = auth.customerId(userId);
        if (customerId == null) {
            throw new ResponseStatusException(FORBIDDEN, "Tài khoản chưa có hồ sơ khách hàng.");
        }
        if (request == null || request.items() == null || request.items().isEmpty()) {
            throw new ResponseStatusException(BAD_REQUEST, "Đơn hàng cần có ít nhất một sản phẩm.");
        }
        List<Map<String, Object>> items = new ArrayList<>();
        for (OrderItemRequest item : request.items()) {
            if (item == null || item.productId() == null || !positive(item.quantity())) {
                throw new ResponseStatusException(BAD_REQUEST, "Sản phẩm và số lượng phải hợp lệ.");
            }
            items.add(Map.of("product_id", item.productId(), "quantity", item.quantity()));
        }
        Map<String, Object> address = address(request.shippingAddress());
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("channel", "ONLINE");
        data.put("customer_id", customerId);
        data.put("items", items);
        data.put("shipping_address", address);
        data.put("customer_note", request.customerNote());

        BackProcessResponse opened = execute("sales_order__open", data, userId);
        Map<String, Object> openedRow = firstRow(opened);
        long orderId = number(openedRow.get("order_id"), "Không nhận được mã đơn hàng.");

        BackProcessResponse confirmed = execute("sales_order__confirm", Map.of("order_id", orderId), userId);
        if (confirmed.getiRc() != 1) {
            throw new ResponseStatusException(CONFLICT,
                    "Đơn " + openedRow.get("order_number") + " đã được tạo nhưng chưa giữ được tồn kho: " + confirmed.getsRs());
        }
        return order(orderId);
    }

    @PostMapping("/orders/{orderId}/confirm")
    public Map<String, Object> confirmOrder(
            @PathVariable long orderId,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        long userId = auth.requireUserId(session);
        Map<String, Object> order = order(orderId);
        ensureOrderAccess(order, userId, session);
        return firstRow(execute("sales_order__confirm", Map.of("order_id", orderId), userId));
    }

    @PostMapping("/orders/{orderId}/payments")
    public Map<String, Object> recordPayment(
            @PathVariable long orderId,
            @RequestBody PaymentRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "SALES");
        if (request == null || !("CASH".equals(request.method()) || "BANK_TRANSFER".equals(request.method()))
                || request.amountVnd() == null || request.amountVnd() <= 0) {
            throw new ResponseStatusException(BAD_REQUEST, "Phương thức và số tiền thanh toán phải hợp lệ.");
        }
        long userId = auth.requireUserId(session);
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("order_id", orderId);
        data.put("method", request.method());
        data.put("amount_vnd", request.amountVnd());
        data.put("idempotency_key", UUID.randomUUID().toString());
        data.put("external_reference", request.externalReference());
        return firstRow(execute("payment__record", data, userId));
    }

    @GetMapping("/inventory")
    public List<Map<String, Object>> inventory(HttpSession session) {
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "WAREHOUSE");
        return jdbc.queryForList("""
                SELECT p.product_id, p.sku, p.product_name, p.unit_code,
                       l.location_id, l.location_code, l.location_name,
                       ib.on_hand_qty, ib.reserved_qty,
                       ib.on_hand_qty - ib.reserved_qty AS available_qty,
                       ib.updated_at
                FROM sales.inventory_balances ib
                JOIN sales.products p ON p.product_id = ib.product_id
                JOIN sales.locations l ON l.location_id = ib.location_id
                WHERE p.is_active AND l.is_active
                ORDER BY l.location_name, p.product_name
                """);
    }

    @GetMapping("/locations")
    public List<Map<String, Object>> locations(HttpSession session) {
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "SALES", "WAREHOUSE");
        return jdbc.queryForList("""
                SELECT location_id, location_code, location_name, location_type
                FROM sales.locations
                WHERE is_active AND can_hold_stock
                ORDER BY allocation_priority, location_name
                """);
    }

    @PostMapping("/inventory/adjust")
    public Map<String, Object> adjustInventory(
            @RequestBody InventoryAdjustmentRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "WAREHOUSE");
        long userId = auth.requireUserId(session);
        if (request == null || request.productId() == null || request.locationId() == null
                || request.quantityDelta() == null || request.quantityDelta() == 0
                || request.reason() == null || request.reason().isBlank()) {
            throw new ResponseStatusException(BAD_REQUEST, "Sản phẩm, địa điểm, mức điều chỉnh khác 0 và lý do là bắt buộc.");
        }
        Map<String, Object> data = Map.of(
                "product_id", request.productId(),
                "location_id", request.locationId(),
                "quantity_delta", request.quantityDelta(),
                "reason", request.reason());
        return firstRow(execute("inventory__adjust", data, userId));
    }

    @GetMapping("/transfers")
    public List<Map<String, Object>> transfers(HttpSession session) {
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "WAREHOUSE");
        return jdbc.queryForList("""
                SELECT t.stock_transfer_id, t.transfer_number, t.transfer_status, t.created_at,
                       src.location_name AS source_location, dst.location_name AS destination_location,
                       COALESCE(json_agg(json_build_object(
                           'product_id', p.product_id, 'sku', p.sku,
                           'product_name', p.product_name, 'quantity', ti.quantity
                       )) FILTER (WHERE ti.stock_transfer_item_id IS NOT NULL), '[]'::json)::text AS items
                FROM sales.stock_transfers t
                JOIN sales.locations src ON src.location_id = t.source_location_id
                JOIN sales.locations dst ON dst.location_id = t.destination_location_id
                LEFT JOIN sales.stock_transfers_items ti ON ti.stock_transfer_id = t.stock_transfer_id
                LEFT JOIN sales.products p ON p.product_id = ti.product_id
                GROUP BY t.stock_transfer_id, src.location_name, dst.location_name
                ORDER BY t.created_at DESC
                LIMIT 100
                """);
    }

    @PostMapping("/transfers")
    @Transactional
    public Map<String, Object> createTransfer(
            @RequestBody CreateTransferRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "WAREHOUSE");
        long userId = auth.requireUserId(session);
        if (request == null || request.sourceLocationId() == null || request.destinationLocationId() == null
                || request.sourceLocationId().equals(request.destinationLocationId())
                || request.items() == null || request.items().isEmpty()) {
            throw new ResponseStatusException(BAD_REQUEST, "Kho đi, kho đến và ít nhất một mặt hàng là bắt buộc.");
        }
        Integer validLocations = jdbc.queryForObject("""
                SELECT COUNT(*) FROM sales.locations
                WHERE location_id IN (?, ?) AND is_active AND can_hold_stock
                """, Integer.class, request.sourceLocationId(), request.destinationLocationId());
        if (validLocations == null || validLocations != 2) {
            throw new ResponseStatusException(BAD_REQUEST, "Hai địa điểm chuyển phải đang hoạt động và có thể giữ tồn.");
        }
        Long transferId = jdbc.queryForObject("""
                WITH new_id AS (
                    SELECT nextval(pg_get_serial_sequence('sales.stock_transfers', 'stock_transfer_id')) AS id
                )
                INSERT INTO sales.stock_transfers (
                    stock_transfer_id, transfer_number, source_location_id,
                    destination_location_id, created_by
                )
                SELECT id,
                       'TR-' || to_char(CURRENT_TIMESTAMP, 'YYYYMMDD') || '-' || lpad(id::text, 10, '0'),
                       ?, ?, ?
                FROM new_id
                RETURNING stock_transfer_id
                """, Long.class, request.sourceLocationId(), request.destinationLocationId(), userId);
        var productIds = new java.util.HashSet<Long>();
        for (TransferItem item : request.items()) {
            if (item == null || item.productId() == null || !positive(item.quantity())
                    || !productIds.add(item.productId())) {
                throw new ResponseStatusException(BAD_REQUEST, "Sản phẩm và số lượng chuyển phải hợp lệ.");
            }
            Boolean activeProduct = jdbc.queryForObject(
                    "SELECT is_active FROM sales.products WHERE product_id = ?",
                    Boolean.class, item.productId());
            if (!Boolean.TRUE.equals(activeProduct)) {
                throw new ResponseStatusException(BAD_REQUEST, "Sản phẩm không tồn tại hoặc đã ngừng kinh doanh.");
            }
            jdbc.update("""
                    INSERT INTO sales.stock_transfers_items (stock_transfer_id, product_id, quantity)
                    VALUES (?, ?, ?)
                    """, transferId, item.productId(), item.quantity());
        }
        return jdbc.queryForMap("""
                SELECT stock_transfer_id, transfer_number, transfer_status
                FROM sales.stock_transfers
                WHERE stock_transfer_id = ?
                """, transferId);
    }

    @PostMapping("/transfers/{transferId}/{action}")
    public Map<String, Object> updateTransfer(
            @PathVariable long transferId,
            @PathVariable String action,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "WAREHOUSE");
        long userId = auth.requireUserId(session);
        String command = switch (action) {
            case "dispatch" -> "stock_transfer__dispatch";
            case "receive" -> "stock_transfer__receive";
            default -> throw new ResponseStatusException(BAD_REQUEST, "Thao tác chuyển kho không hợp lệ.");
        };
        return firstRow(execute(command, Map.of("stock_transfer_id", transferId), userId));
    }

    @PostMapping("/orders/{orderId}/dispatch")
    public Map<String, Object> dispatchOrder(
            @PathVariable long orderId,
            @RequestBody DispatchRequest request,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "SALES", "WAREHOUSE");
        long userId = auth.requireUserId(session);
        List<Map<String, Object>> items = new ArrayList<>();
        if (request == null || request.locationId() == null || request.items() == null || request.items().isEmpty()) {
            throw new ResponseStatusException(BAD_REQUEST, "Vui lòng chọn số lượng cần xuất.");
        }
        for (DispatchItem item : request.items()) {
            if (item == null || item.orderItemId() == null || !positive(item.quantity())) {
                throw new ResponseStatusException(BAD_REQUEST, "Mặt hàng và số lượng xuất phải hợp lệ.");
            }
            items.add(Map.of("order_item_id", item.orderItemId(), "quantity", item.quantity()));
        }
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("order_id", orderId);
        data.put("location_id", request.locationId());
        data.put("fulfillment_type", "DELIVERY");
        data.put("items", items);
        data.put("tracking_number", request.trackingNumber());
        return firstRow(execute("fulfillment__dispatch", data, userId));
    }

    @PostMapping("/fulfillments/{fulfillmentId}/delivered")
    public Map<String, Object> markDelivered(
            @PathVariable long fulfillmentId,
            HttpSession session,
            @RequestHeader(value = "X-CSRF-TOKEN", required = false) String csrfToken) {
        auth.verifyCsrf(session, csrfToken);
        auth.requireAnyRole(session, "ADMIN", "MANAGER", "SALES", "WAREHOUSE");
        return firstRow(execute("fulfillment__mark_delivered",
                Map.of("fulfillment_id", fulfillmentId), auth.requireUserId(session)));
    }

    private Map<String, Object> address(ShippingAddress address) {
        if (address == null || blank(address.recipientName()) || blank(address.phone())
                || blank(address.addressLine()) || blank(address.province())) {
            throw new ResponseStatusException(BAD_REQUEST, "Vui lòng nhập người nhận, số điện thoại, địa chỉ và tỉnh/thành.");
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("recipient_name", address.recipientName().trim());
        result.put("phone", address.phone().trim());
        result.put("address_line", address.addressLine().trim());
        result.put("ward", address.ward());
        result.put("district", address.district());
        result.put("province", address.province().trim());
        return result;
    }

    private Map<String, Object> order(long orderId) {
        try {
            return jdbc.queryForMap("""
                    SELECT o.order_id, o.order_number, o.channel, o.customer_id, o.created_by,
                           o.order_status, o.payment_status, o.estimated_total_vnd,
                           o.opened_at, o.shipping_address_snapshot::text AS shipping_address_snapshot, o.customer_note,
                           c.full_name AS customer_name, c.email AS customer_email
                    FROM sales.sales_orders o
                    LEFT JOIN sales.customers c ON c.customer_id = o.customer_id
                    WHERE o.order_id = ?
                    """, orderId);
        } catch (org.springframework.dao.EmptyResultDataAccessException exception) {
            throw new ResponseStatusException(org.springframework.http.HttpStatus.NOT_FOUND, "Không tìm thấy đơn hàng.");
        }
    }

    private void ensureOrderAccess(Map<String, Object> order, long userId, HttpSession session) {
        if (hasRole(session, "ADMIN", "MANAGER", "SALES", "WAREHOUSE")) {
            return;
        }
        Long customerId = auth.customerId(userId);
        if (!"ONLINE".equals(order.get("channel"))
                || customerId == null
                || !customerId.equals(((Number) order.get("customer_id")).longValue())) {
            throw new ResponseStatusException(FORBIDDEN, "Bạn không có quyền truy cập đơn hàng này.");
        }
    }

    private boolean hasRole(HttpSession session, String... roles) {
        var currentRoles = auth.roles(session);
        for (String role : roles) {
            if (currentRoles.contains(role)) {
                return true;
            }
        }
        return false;
    }

    private BackProcessResponse execute(String command, Map<String, Object> data, long userId) {
        BackProcessResponse response = commands.executeCommand(command, data, userId);
        if (response.getiRc() != 1) {
            throw new ResponseStatusException(CONFLICT, response.getsRs());
        }
        return response;
    }

    private Map<String, Object> firstRow(BackProcessResponse response) {
        if (response.getiRc() != 1) {
            throw new ResponseStatusException(CONFLICT, response.getsRs());
        }
        if (response.getData() == null || response.getData().isEmpty()) {
            return Map.of("success", true);
        }
        return response.getData().get(0);
    }

    private long number(Object value, String message) {
        if (value instanceof Number number) {
            return number.longValue();
        }
        throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR, message);
    }

    private boolean blank(String value) {
        return value == null || value.isBlank();
    }

    private boolean positive(Double value) {
        return value != null && Double.isFinite(value) && value > 0;
    }

    public record OrderItemRequest(Long productId, Double quantity) {}
    public record ShippingAddress(String recipientName, String phone, String addressLine,
                                  String ward, String district, String province) {}
    public record CreateOrderRequest(List<OrderItemRequest> items, ShippingAddress shippingAddress,
                                     String customerNote) {}
    public record PaymentRequest(String method, Long amountVnd, String externalReference) {}
    public record StaffRequest(String email, String password, String displayName, String roleCode) {}
    public record InventoryAdjustmentRequest(Long productId, Long locationId, Double quantityDelta, String reason) {}
    public record TransferItem(Long productId, Double quantity) {}
    public record CreateTransferRequest(Long sourceLocationId, Long destinationLocationId, List<TransferItem> items) {}
    public record DispatchItem(Long orderItemId, Double quantity) {}
    public record DispatchRequest(Long locationId, List<DispatchItem> items, String trackingNumber) {}
}
