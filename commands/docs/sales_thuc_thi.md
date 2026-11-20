# Sales Management - Nhật ký triển khai và cấu trúc hiện có

**Cập nhật:** 2026-11-19

Tài liệu này là bản đồ kỹ thuật cho AI/developer tiếp tục dự án. Người dùng xác nhận database Sales và các function xử lý đã có; phiên làm việc chưa truy cập database để xác minh schema, routine đang triển khai hoặc kết quả seed/migration. Khung dự án Java Spring Boot đã được khởi tạo độc lập tại `Sales_project`.

Quy tắc ghi tài liệu:

1. Đã thiết kế: đã ghi yêu cầu hoặc contract.
2. Đã viết SQL: đã có bảng/function trong file draft.
3. Đã chạy test DB: chỉ ghi sau khi có bằng chứng PostgreSQL.
4. Đã test: chỉ ghi sau khi có kết quả integration/unit test.
5. Đã duyệt: chỉ ghi sau khi người dùng xác nhận.

## 1. Quyết định baseline đã chốt

| Chủ đề | Quyết định |
|---|---|
| Giảm giá | Promotion giảm cố định trên một đơn vị sản phẩm, không cộng dồn, chọn mức giảm lớn nhất trong các promotion hợp lệ và có thời hạn. |
| Giá | Giá khóa lúc mở đơn; Sales không override; đổi giá phải đề xuất và Admin/Manager duyệt. |
| VAT/làm tròn | Giá bán chưa VAT; VAT lấy tại lúc mở đơn; hóa đơn theo từng fulfillment; tính VAT theo nhóm thuế và phân bổ largest remainder. |
| Thanh toán online | Online giữ hàng 15 phút; phải thanh toán đủ trước giao; hết hạn giải phóng reservation và có thể tạo refund pending. |
| Trả hàng | Cho return trong 30 ngày từ delivered_at; Admin/Manager duyệt; kiểm tra hàng; refund giới hạn trong số tiền đã thu. |
| Phân bổ kho | Hệ thống tự phân bổ theo `allocation_priority ASC, location_id ASC`; client không gửi allocation. |
| Role | `ADMIN`, `MANAGER`, `SALES`, `WAREHOUSE`, `CUSTOMER`; chưa có warehouse assignment. |
| API | Hỗ trợ cả hai phong cách: Dispatcher `POST /backProcess` (với envelope `{cmd,data}` gọi Stored Procedure `sales_process_command`) và RESTful API endpoints chuẩn (`/api/v1/...`). |
| Công nghệ | Java 21, Spring Boot (parent 4.1.2), PostgreSQL driver, JDBC/HikariCP, Flyway; skeleton project đã khởi tạo. |
| Đơn cửa hàng | `DRAFT -> CONFIRMED -> PARTIALLY_FULFILLED/FULFILLED`; khách rời cửa hàng thì nhân viên hủy sang `CANCELLED`. |

## 2. Quy tắc tiền tố tên

Tên bảng và function dùng tiền tố theo nhóm nghiệp vụ:

| Nhóm | Tiền tố bảng/function |
|---|---|
| Xác thực/role | `auth_` |
| Khách hàng | `customers_` |
| Địa điểm/kho | `locations_` |
| Sản phẩm/giá/thuế | `products_` |
| Khuyến mại | `promotions_` |
| Đơn hàng | `sales_` |
| Tồn kho/reservation/movement | `inventory_` |
| Giao hàng | `fulfillments_` |
| Điều chuyển kho | `stock_transfers_` |
| Thanh toán | `payments_` |
| Trả hàng | `returns_` |
| Hoàn tiền | `refunds_` |
| Hóa đơn | `invoices_` |
| Báo cáo | `reports_` |

Ví dụ:

- `sales.products`
- `sales.products_prices`
- `sales.products_categories`
- `sales.fulfillments`
- `sales.fulfillments_items`
- `sales.returns`
- `sales.returns_items`
- `sales.invoices`
- `sales.invoices_items`

Function theo cùng tiền tố:

- `sales.products_propose_price`
- `sales.sales_confirm_order`
- `sales.payments_record`
- `sales.fulfillments_dispatch`
- `sales.returns_request`
- `sales.invoices_issue`
- `sales.reports_weekly_sales`
- `sales.sales_process_command`

## 3. Trạng thái hiện tại

| Hạng mục | Trạng thái |
|---|---|
| Repository | Tách thành project độc lập `Sales_project` tại `C:\Ttap\Sales_spring\Sales_project` (không còn nằm chung gw-asset-management). |
| PostgreSQL database | Đã kết nối thành công tới `jdbc:postgresql://localhost:5432/Sales?currentSchema=sales`. Xác minh thực tế đã có đầy đủ **30 bảng** và **24 routines** trong schema `sales`, có sẵn dữ liệu mẫu. |
| Schema `sales` & DDL draft | Đã có trên CSDL thật; đồng thời lưu trữ source DDL tại `sql/sales_management_schema.sql` (30 bảng). |
| Số bảng | 30 bảng trong schema `sales`. |
| Số function/procedure | 23 function và 1 procedure (`sales_process_command`) trong schema `sales` (file nguồn `sql/sales_management_functions.sql`). |
| Dữ liệu mẫu | Đã có sẵn trên DB thật (ví dụ `auth_users`: 4 rows, `products`: 4 rows, `sales_orders`: 4 rows); source seed tại `sql/sales_management_sample_data.sql`. |
| Migration legacy | Đã đồng bộ vào `sql/sales_management_migrate_legacy_names.sql` và `sql/sales_management_drop_functions.sql`. |
| Postman | Đã đồng bộ vào `docs/sales_management.postman_collection.json`, `docs/sales_management_postman_design.md` và `docs/sales_management_functions_update_design.md`. |
| Dispatcher | **Đã hoàn thành và kiểm thử thành công**: Procedure `sales.sales_process_command` đã sửa lỗi `btrim(p_cursor::text)`; Java Dispatcher Controller `POST /backProcess` đã hoạt động và pass 100% tests. |
| Java/Spring | Đã triển khai tầng Dispatcher (`BackProcessController`, `BackProcessService`, `BackProcessRequest`, `BackProcessResponse`); kết nối PostgreSQL HikariCP thành công; đã viết integration tests MockMvc và JDBC. Chưa viết RESTful controllers / repositories. |
| Migration/test/CI | Đã có bộ test `BackProcessControllerTest`, `BackProcessProcedureTest`, `SalesProjectApplicationTests` (5/5 passed). Chưa tích hợp Flyway versioned migration. |

## 4. Danh mục bảng theo nhóm

### 4.1 Authentication và phân quyền

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.auth_users` | `user_id` | `email` UNIQUE. |
| `sales.auth_roles` | `role_id` | `role_code` UNIQUE. |
| `sales.auth_user_roles` | `(user_id, role_id)` | FK `auth_users.user_id`, `auth_roles.role_id`. |

Chưa có login/session/token implementation.

### 4.2 Khách hàng và địa điểm

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.customers` | `customer_id` | `user_id -> auth_users.user_id`, UNIQUE và nullable. |
| `sales.customers_addresses` | `address_id` | `customer_id -> customers.customer_id`. |
| `sales.locations` | `location_id` | `location_code` UNIQUE; có `allocation_priority`, `can_hold_stock`, `is_active`. |

### 4.3 Sản phẩm, giá, thuế và promotion

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.products_categories` | `category_id` | `parent_id -> chính bảng này`; category code UNIQUE. |
| `sales.products_tax_categories` | `tax_category_id` | `tax_code` UNIQUE. |
| `sales.products_tax_rates` | `tax_rate_id` | FK tax category/user; valid time; rate 0-100. |
| `sales.products` | `product_id` | FK category/tax category; SKU UNIQUE. |
| `sales.products_prices` | `product_price_id` | FK product/proposer/approver; approval status; effective time. |
| `sales.promotions` | `promotion_id` | Promotion code UNIQUE; valid time. |
| `sales.promotions_products` | `(promotion_id, product_id)` | Discount cố định trên mỗi đơn vị; discount > 0. |

### 4.4 Đơn hàng

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.sales_orders` | `order_id` | `order_number` UNIQUE; FK customer/creator; order/payment status. |
| `sales.sales_order_items` | `order_item_id` | FK order/product/price/promotion/tax; UNIQUE `(order_id, product_id)`. |
| `sales.sales_order_status_history` | `history_id` | FK order/actor; lưu old/new status. |

### 4.5 Tồn kho

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.inventory_balances` | `(product_id, location_id)` | `reserved_qty <= on_hand_qty`. |
| `sales.inventory_reservations` | `reservation_id` | FK order item/location; fulfilled/released không vượt reserved. |
| `sales.inventory_movements` | `movement_id` | FK product/location/user; source_type/source_id polymorphic. |

### 4.6 Giao hàng và điều chuyển

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.fulfillments` | `fulfillment_id` | FK order/location/creator; status DISPATCHED/DELIVERED/CANCELLED. |
| `sales.fulfillments_items` | `fulfillment_item_id` | FK fulfillment/order item; UNIQUE `(fulfillment_id, order_item_id)`. |
| `sales.stock_transfers` | `stock_transfer_id` | FK source/destination/actors; status DRAFT/DISPATCHED/RECEIVED/CANCELLED. |
| `sales.stock_transfers_items` | `stock_transfer_item_id` | FK transfer/product; UNIQUE `(stock_transfer_id, product_id)`. |

### 4.7 Thanh toán, trả hàng, refund và hóa đơn

| Bảng | PK | FK/ràng buộc chính |
|---|---|---|
| `sales.payments` | `payment_id` | FK order/receiver; UNIQUE `(order_id, idempotency_key)`. |
| `sales.returns` | `return_id` | FK order/requester/approver/inspector; trạng thái return. |
| `sales.returns_items` | `return_item_id` | FK return/fulfillment item; restock không vượt quantity. |
| `sales.refunds` | `refund_id` | FK order/return/actors; `source_key` UNIQUE. |
| `sales.invoices` | `invoice_id` | FK order/fulfillment/issuer; fulfillment chỉ có một invoice. |
| `sales.invoices_items` | `invoice_item_id` | FK invoice/fulfillment item/product. |
| `sales.invoices_tax_summaries` | `(invoice_id, vat_rate_snapshot)` | Tổng VAT theo từng mức thuế trong invoice. |

## 5. Danh mục function/procedure

### 5.1 Auth và đơn hàng

| Function | Signature tóm tắt | Trách nhiệm |
|---|---|---|
| `sales.auth_require_role` | `(p_user_id, p_allowed_roles) -> VOID` | Kiểm tra active user và role. |
| `sales.sales_open_order` | `(channel, customer_id, actor, items, address, note) -> TABLE` | Mở DRAFT, snapshot giá/VAT/promotion. |
| `sales.sales_confirm_order` | `(order_id, actor) -> TABLE` | Tự phân bổ kho theo priority/location và giữ reservation. |
| `sales.sales_cancel_order` | `(order_id, actor, reason) -> VOID` | Hủy và giải phóng reservation/refund phù hợp. |

### 5.2 Sản phẩm, thanh toán, giao hàng

| Function | Signature tóm tắt | Trách nhiệm |
|---|---|---|
| `sales.products_propose_price` | `(product_id, price, valid_from, actor) -> BIGINT` | Tạo đề xuất giá PENDING. |
| `sales.products_approve_price` | `(product_price_id, approver) -> VOID` | Duyệt giá. |
| `sales.payments_record` | `(order_id, method, amount, key, reference, actor) -> TABLE` | Ghi tiền và cập nhật payment status. |
| `sales.payments_refresh_status` | `(order_id) -> TEXT` | Tính lại payment status. |
| `sales.inventory_expire_online_orders` | `(batch_size) -> INTEGER` | Batch hết hạn online; scheduler gọi. |
| `sales.fulfillments_dispatch` | `(order, location, type, items, actor, tracking) -> BIGINT` | Dispatch hoặc bàn giao tại cửa hàng. |
| `sales.fulfillments_mark_delivered` | `(fulfillment_id, actor) -> VOID` | Ghi giao thành công và delivered_at. |
| `sales.invoices_issue` | `(fulfillment_id, actor) -> BIGINT` | Lập invoice theo từng fulfillment. |
| `sales.reports_weekly_sales` | `(week_start, actor) -> TABLE` | Báo cáo tuần bắt đầu Thứ Hai. |

### 5.3 Refund, return, inventory

| Function | Signature tóm tắt | Trách nhiệm |
|---|---|---|
| `sales.refunds_request_overpayment` | `(order_id, amount, key, actor) -> BIGINT` | Tạo refund thừa có idempotency. |
| `sales.refunds_process_method` | `(refund_id, method, actor) -> VOID` | Chọn CASH/BANK_TRANSFER. |
| `sales.refunds_complete` | `(refund_id, actor) -> VOID` | Hoàn tất refund. |
| `sales.returns_request` | `(order_id, items, reason, actor) -> BIGINT` | Yêu cầu return trong 30 ngày. |
| `sales.returns_approve` | `(return_id, approved, actor) -> VOID` | Duyệt/từ chối. |
| `sales.returns_inspect` | `(return_id, inspection, actor) -> VOID` | Kiểm tra và ghi restock quantity. |
| `sales.returns_complete` | `(return_id, actor) -> BIGINT` | Restock và tạo refund nếu cần. |
| `sales.inventory_adjust` | `(product, location, delta, reason, actor) -> VOID` | Điều chỉnh tồn. |
| `sales.stock_transfers_dispatch` | `(transfer_id, actor) -> VOID` | Xuất kho nguồn. |
| `sales.stock_transfers_receive` | `(transfer_id, actor) -> VOID` | Nhận kho đích. |
| `sales.sales_process_command` | `(cmd, json_input, actor_id, cursor) -> cursor` | Dispatcher cho `/backProcess`. |

## 6. Luồng chính

1. `sales_open_order` đọc giá/VAT/promotion hiệu lực, tạo order/items và estimated total.
2. `sales_confirm_order` tự lấy location theo priority, tạo reservation, chuyển CONFIRMED.
3. Online đặt expires_at 15 phút. `inventory_expire_online_orders` giải phóng reservation và xử lý refund pending.
4. `payments_record` ghi thanh toán partial/overpayment.
5. `fulfillments_dispatch` xuất hàng, `fulfillments_mark_delivered` ghi giao thành công.
6. `invoices_issue` lập hóa đơn riêng cho từng fulfillment.
7. Return: `returns_request -> returns_approve -> returns_inspect -> returns_complete`.
8. Refund: `refunds_request_overpayment/refund khác -> refunds_process_method -> refunds_complete`.

## 7. Rủi ro còn mở

- Chưa có bằng chứng độc lập trong phiên này về việc SQL source trong repository đã được parse/chạy hoặc integration-test; người dùng xác nhận database và các function đã triển khai.
- Chưa có warehouse assignment trong role model.
- Chưa có login/auth project.
- Chưa có read/detail function; Postman chưa tự động end-to-end.
- Chưa có migration versioned và database test; migration legacy mới là SQL chưa chạy.
- Migration chuyển 30 bảng mục tiêu vào schema `sales`, đổi tên các bảng legacy và thêm `locations.allocation_priority`; routines đã triển khai có thể cần được cập nhật/redeploy sau khi đổi schema/tên.
- Inventory source polymorphic chưa có FK.
- Tên bảng/function đã đổi theo prefix và dispatcher draft đã có; toàn bộ SQL vẫn cần parse/run trên PostgreSQL để tìm lỗi reference hoặc runtime.
- `sales_confirm_order` đã thay đổi contract: không nhận allocation JSON, thay vào đó tự phân bổ.

## 8. Artifacts liên quan

- `docs/sales_ban_giao.md`: Bàn giao nghiệp vụ (đã có trong `Sales_project\docs\`).
- `docs/sales_thuc_thi.md`: Nhật ký cấu trúc/nhật ký triển khai (đã có trong `Sales_project\docs\`).
- `sales_management_functions.sql`: Nguồn 23 functions + 1 procedure (hiện ở `C:\Ttap\gw-asset-management (1)\gw-asset-management\sales_management_functions.sql`).
- `sales_management_schema.sql`: DDL 30 bảng schema `sales` (hiện ở Copilot session workspace).
- `sales_management_sample_data.sql`: Dữ liệu mẫu (hiện ở `C:\Ttap\gw-asset-management (1)\gw-asset-management\sales_management_sample_data.sql`).
- `sales_management_migrate_legacy_names.sql`: Migration đổi tên legacy (hiện ở `C:\Ttap\gw-asset-management (1)\gw-asset-management\`).
- `sales_management_drop_functions.sql`: Script dọn dẹp function cũ (hiện ở `C:\Ttap\gw-asset-management (1)\gw-asset-management\`).
- `docs/sales_management_postman_design.md` & `docs/sales_management.postman_collection.json`: Thiết kế & collection Postman draft (hiện ở `C:\Ttap\gw-asset-management (1)\gw-asset-management\docs\`).

## 9. Bước tiếp theo

1. **Làm rõ với người dùng trước khi code tiếp**:
   - Xác nhận có chuyển các file SQL draft (`schema`, `functions`, `sample_data`, `migrate`) và tài liệu Postman từ `gw-asset-management (1)` vào trực tiếp `Sales_project` hay không.
   - Thông tin kết nối PostgreSQL (host, port, database name, user, password, schema) để cấu hình `application.properties`.
   - Lựa chọn kiến trúc tầng truy cập dữ liệu và API:
     - Giữ API dispatch `POST /backProcess` gọi stored procedure `sales_process_command` (giống kiến trúc Asset Management gateway) hay xây dựng RESTful API chuẩn (`/api/v1/orders`, v.v.) kết hợp Spring Data JPA / JDBC / MyBatis?
2. Đồng bộ các file SQL và cấu hình Flyway migration vào `Sales_project/src/main/resources/db/migration/`.
3. Kiểm tra kết nối DB, kiểm thử chạy schema và functions trên database test.
4. Triển khai các tầng Java backend (Entity/DTO, Repository, Service, Controller/Dispatcher, Security/Auth).
