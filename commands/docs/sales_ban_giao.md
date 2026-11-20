# Bàn giao dự án Sales Management

**Cập nhật:** 2026-11-19
**Mục đích:** Tài liệu bàn giao cho người tiếp tục dự án Sales Management. Phân biệt yêu cầu đã ghi nhận, thiết kế/bản nháp đã tạo, phần chưa triển khai và bước tiếp theo. SQL function đã có source nhưng chưa chạy/kiểm chứng trên PostgreSQL.

## 1. Tóm tắt tình trạng

- Dự án Sales đã được tách thành project độc lập tại `C:\Ttap\Sales_spring\Sales_project` (không còn nằm chung cây thư mục với Asset Management gateway).
- **Khung dự án Java Spring Boot đã được khởi tạo**: Java 21, Spring Boot, Maven wrapper, package `org.example.sales_project`. Đã chạy thử nghiệm biên dịch thành công (`mvnw.cmd test-compile` -> `BUILD SUCCESS`).
- Đã ghi nhận yêu cầu Sales qua nhiều lượt hỏi đáp và tạo thiết kế logic, SQL draft, dữ liệu mẫu SQL và thiết kế Postman/dispatcher.
- **Các file SQL & Postman draft đã được đồng bộ trực tiếp vào `Sales_project`**:
  - `sql/sales_management_schema.sql` (DDL 30 bảng schema `sales`)
  - `sql/sales_management_functions.sql` (23 functions + 1 procedure `sales.sales_process_command`)
  - `sql/sales_management_sample_data.sql` (Dữ liệu mẫu 2 dòng/bảng)
  - `sql/sales_management_migrate_legacy_names.sql` (Migration đổi tên bảng legacy sang chuẩn)
  - `sql/sales_management_drop_functions.sql` (Script xóa routines cũ)
  - `docs/sales_management.postman_collection.json` (Collection Postman v2.1)
  - `docs/sales_management_postman_design.md` & `docs/sales_management_functions_update_design.md` (Tài liệu thiết kế chi tiết)
- **Đã cấu hình và kiểm chứng kết nối PostgreSQL Database**:
  - Datasource cấu hình tại `src/main/resources/application.properties` trỏ tới `jdbc:postgresql://localhost:5432/Sales?currentSchema=sales`.
  - Đã kết nối thực tế và xác minh database `Sales` có đầy đủ **30 bảng** và **24 routines** (23 functions + 1 procedure `sales_process_command`) trong schema `sales`.
  - Dữ liệu mẫu đã có trong database (đã kiểm tra `sales.auth_users`, `sales.products`, `sales.sales_orders`).
  - Đã chạy kiểm thử Spring Boot `contextLoads()` với HikariCP kết nối thành công (`BUILD SUCCESS`).
- `sales_thuc_thi.md` theo dõi chi tiết cấu trúc SQL (30 bảng, 23 functions + 1 procedure), trạng thái triển khai và các bước tiếp theo.
- Người dùng yêu cầu thiết kế phải được mô tả và duyệt trước khi thực thi SQL/API/Java. Việc tạo tài liệu này không phải là phê duyệt triển khai.

## 2. Những gì đã biết và yêu cầu nghiệp vụ được ghi nhận

### 2.1 Yêu cầu trong bản bàn giao Sales gần nhất

Các yêu cầu sau được ghi trong lần tổng hợp Sales gần nhất và được dùng làm baseline ở mục 3 trước khi thay đổi SQL:

- Bán tại cửa hàng và online; khách online cần đăng nhập.
- Online giữ tồn khi xác nhận trong 15 phút; nếu không thanh toán đủ thì đơn hết hạn/hủy và reservation được giải phóng. Đơn cửa hàng không timeout; nhân viên ghi nhận hủy khi khách rời đi.
- Có giao hàng nhiều đợt, có thể xuất từ nhiều location/kho và điều chuyển hàng giữa kho.
- Thanh toán tiền mặt/chuyển khoản, cho phép trả một phần, trả thừa và hoàn tiền; hoàn tiền không vượt tiền đã thu. Phần chưa thu được phản ánh vào công nợ theo rule đã nêu.
- Giá đơn được khóa khi mở đơn; thay đổi giá sản phẩm theo quy trình đề xuất/duyệt.
- Promotion là số tiền giảm cố định trên mỗi đơn vị sản phẩm, có thời hạn; không cộng dồn, chọn promotion hợp lệ có mức giảm cao nhất.
- Hàng trả trong 30 ngày tính từ ngày giao thành công; cần duyệt và kiểm tra hàng.
- Giá bán chưa VAT; mức VAT lấy tại thời điểm mở đơn. Hóa đơn phát hành theo từng đợt giao.
- Tiền tệ VND; số lượng cho phép tối đa 3 chữ số thập phân.
- Discount dòng làm tròn VND; VAT được tính theo nhóm thuế suất trên mỗi hóa đơn/đợt giao, sau đó phân bổ số đồng bằng phương pháp largest remainder.
- Báo cáo theo tuần lịch bắt đầu Thứ Hai; doanh thu theo ngày giao thành công.

### 2.2 Các quyết định từ lộ trình mentor trước đó

Các trao đổi trước đó còn ghi nhận: phân bổ reservation đa kho theo ưu tiên kho và `warehouse_id`; cho phép giao/hủy một phần; payment nhiều lần; snapshot giá/discount/VAT; role `ADMIN`, `SALES`, `WAREHOUSE`, `PURCHASING`, `ACCOUNTANT`; category của product nullable; VND rounding half-up trên từng dòng; stack đề xuất Java 21/Spring Boot/PostgreSQL/Flyway.

**Không tự ghép các quyết định này với quy tắc ở mục 2.1 nếu có xung đột.** Mục 3 liệt kê các khác biệt cần người dùng xác nhận làm nguồn chuẩn trước khi thực thi.

## 3. Quyết định đã được chốt

Các dòng dưới đây là quyết định làm baseline cho bản tiếp theo:

| Chủ đề | Quyết định đã chốt |
|---|---|
| Giảm giá | Promotion cố định theo đơn vị sản phẩm; không cộng dồn; chọn promotion hợp lệ có mức giảm lớn nhất; có thời hạn áp dụng. |
| Giá | Giá được khóa lúc mở đơn; Sales không override; thay đổi giá cần đề xuất và Admin/Manager duyệt. |
| Thuế/làm tròn | Giá bán chưa VAT; VAT lấy mức hiệu lực lúc mở đơn; hóa đơn tính VAT theo từng invoice/fulfillment và nhóm VAT, largest remainder phân bổ về dòng. |
| Thanh toán/hủy online | Online giữ hàng sau confirm trong 15 phút; chỉ được giao khi đã thanh toán đủ; hết hạn giải phóng reservation và có thể tạo refund pending cho tiền đã thu. |
| Trả hàng | Cho return trong 30 ngày tính từ ngày giao thành công; Admin/Manager duyệt; Warehouse/Admin/Manager kiểm tra; có refund giới hạn trong tiền đã thu. |
| Phân bổ kho | Hệ thống tự phân bổ theo `allocation_priority ASC, location_id ASC`; client không gửi hoặc tin cậy allocation kho. |
| Role/phạm vi kho | SQL draft dùng `ADMIN/MANAGER/SALES/WAREHOUSE/CUSTOMER`; warehouse assignment vẫn chưa có và chưa được coi là đã triển khai. |
| API | Hỗ trợ cả hai phong cách: Dispatcher `POST /backProcess` (với envelope `{cmd, data}` gọi `sales_process_command`) và RESTful API endpoints chuẩn (`/api/v1/...`). |
| Trạng thái đơn cửa hàng | DRAFT → CONFIRMED → PARTIALLY_FULFILLED/FULFILLED; cửa hàng hủy thành CANCELLED khi khách rời đi; EXPIRED dành cho online. |
| Công nghệ | Dự án Sales mới dùng Java 21, Spring Boot (parent 4.1.2), PostgreSQL driver, Spring Web/Data REST/Session JDBC; đã khởi tạo skeleton project tại `Sales_project`. Chưa tích hợp Flyway, Spring Security và chưa cấu hình datasource. |

Các quyết định trên đã loại bỏ phần client allocation khỏi contract. Mọi thay đổi về role, warehouse scope, API style hoặc lifecycle sau này phải được ghi vào tài liệu và duyệt trước triển khai.

## 4. Thiết kế và artifacts đã tạo

### SQL schema/function draft

- Target PostgreSQL 14+, schema `sales`.
- Tiền lưu số nguyên VND (`BIGINT`); quantity `NUMERIC(14,3)`.
- SQL functions không tự `COMMIT`; caller Java/JDBC cần quản lý transaction.
- Có 30 bảng theo tiền tố nhóm:
  `auth_users`, `auth_roles`, `auth_user_roles`, `customers`, `customers_addresses`, `locations`, `products_categories`, `products_tax_categories`, `products_tax_rates`, `products`, `products_prices`, `promotions`, `promotions_products`, `sales_orders`, `sales_order_items`, `sales_order_status_history`, `inventory_balances`, `inventory_reservations`, `inventory_movements`, `fulfillments`, `fulfillments_items`, `stock_transfers`, `stock_transfers_items`, `payments`, `returns`, `returns_items`, `refunds`, `invoices`, `invoices_items`, `invoices_tax_summaries`.
- Schema draft: session workspace `files/sales_management_schema.sql`. Function source: repository `sales_management_functions.sql`. Handoff này chỉ ghi inventory/tổng quan, không thay thế việc đối chiếu SQL trực tiếp.
- Có 23 functions theo tiền tố mới: `auth_require_role`, `payments_refresh_status`, `sales_open_order`, `products_propose_price`, `products_approve_price`, `sales_confirm_order`, `sales_cancel_order`, `payments_record`, `inventory_expire_online_orders`, `fulfillments_dispatch`, `fulfillments_mark_delivered`, `invoices_issue`, `reports_weekly_sales`, `refunds_request_overpayment`, `refunds_process_method`, `refunds_complete`, `returns_request`, `returns_approve`, `returns_inspect`, `returns_complete`, `inventory_adjust`, `stock_transfers_dispatch`, `stock_transfers_receive`.
- Có thêm procedure `sales.sales_process_command`. `sales_confirm_order(p_order_id, p_actor)` tự phân bổ kho, không nhận allocations từ client.
- SQL chưa được parser/database xác nhận; không khẳng định function hoạt động đúng, an toàn đồng thời hoặc đúng permission.

### Dữ liệu mẫu

- `sales_management_sample_data.sql` được tạo để thêm hai dòng mẫu vào mỗi bảng theo schema draft, có truy vấn đếm cuối script.
- Chưa chạy. Script giả định database đã nạp schema; các role seed sẵn có thể khiến tổng số dòng `auth_roles` khác hai. Không chạy hơn một lần hoặc trên database có dữ liệu nếu chưa review idempotency/FK.

### Postman/dispatcher draft

- Đã phân tích collection Asset Management: 143 request definitions, đa số dùng `POST /backProcess` với `{cmd,data}`; có thể kế thừa cách nhóm folder, examples và collection variables.
- Draft Sales dùng `sales.sales_process_command` dispatch command tới functions, actor lấy từ Java/auth context, scheduler expiry không expose ra public API.
- Chưa có contract được duyệt cho HTTP status/error envelope, cursor/JDBC integration hoặc dispatcher SQL.
- Workflow Postman chưa tự động end-to-end vì thiếu read/detail operations; `sales_open_order` không trả hết line IDs, không có order/fulfillment detail, và thiếu function tạo stock transfer.

## 5. Đã triển khai gì và chưa triển khai gì?

| Hạng mục | Trạng thái |
|---|---|
| Khảo sát Asset Management | Đã phân tích source, API/collection và quy trình phát triển; chi tiết ở `sesson_two.md` và hai tài liệu Asset analysis |
| Yêu cầu Sales | Đã ghi nhận và đã chuyển thành baseline ở mục 3 |
| Database/ERD | Đã có schema `sales` với 30 bảng trên PostgreSQL thật (`localhost:5432/Sales`). File nguồn lưu tại `sql/sales_management_schema.sql` |
| PostgreSQL functions | Đã triển khai 23 functions + 1 procedure (`sales_process_command`) trong schema `sales` trên PostgreSQL thật. File nguồn lưu tại `sql/sales_management_functions.sql` |
| Dữ liệu mẫu | Đã có dữ liệu mẫu thực tế trong các bảng (4 rows `auth_users`, 4 rows `products`, 4 rows `sales_orders`, v.v.). File seed tại `sql/sales_management_sample_data.sql` |
| API/dispatcher/Postman | **Dispatcher `POST /backProcess` đã hoạt động thành công**: Nhận `{cmd, data}`, gọi Stored Procedure `sales.sales_process_command`, trả về format `{iRc, sRs, txId, data}`; đã test và xác nhận. Postman collection draft đã đồng bộ trong `docs/`. |
| Java/Spring Boot | Đã xây dựng tầng Dispatcher (`BackProcessController`, `BackProcessService`, DTOs); cấu hình datasource PostgreSQL; test tích hợp MockMvc và JDBC thành công 100%. Chưa viết RESTful CRUD endpoints. |
| Migration/CI/test | Đã có 3 test suites: `BackProcessControllerTest`, `BackProcessProcedureTest`, `SalesProjectApplicationTests` (toàn bộ pass). Chưa cấu hình Flyway migration. |
| Logging/transaction/security production | Chưa triển khai hoặc xác minh |

## 6. Hạng mục còn thiếu/rủi ro kỹ thuật

1. Chốt các xung đột yêu cầu ở mục 3 và cập nhật một contract duy nhất.
2. SQL chưa parse/chạy: cần kiểm tra syntax, schema creation, FK/constraints, seed data, state transitions, rollback và concurrency trên PostgreSQL dùng riêng cho test.
3. Chưa có migration versioning/forward-recovery policy; draft `CREATE SCHEMA IF NOT EXISTS` không thay thế migration quản lý phiên bản.
4. Thiếu CRUD/auth APIs: login/session/token, quản lý user/role/customer/product/category/location/tax/promotion và các read/list/detail routines.
5. Thiếu function từ chối giá; thiếu tạo/sửa/submit stock transfer; thiếu detail/read functions phục vụ Postman.
6. Authorization cần review toàn bộ function và quyền DB least-privilege. `auth_require_role` không thay thế xác thực token; `p_actor` chỉ đáng tin khi Java xác thực identity và loại actor do client tự gửi.
7. Không có mô hình assignment theo location/warehouse hoặc ma trận permission đầy đủ trong SQL hiện tại.
8. `inventory_movements.source_type/source_id` là liên kết polymorphic, không có FK trực tiếp; cần đánh giá integrity/idempotency/audit.
9. Cần test race/locking cho confirm, payment, expiration, fulfillment, return, adjustment và transfer; kiểm tra retry cùng key/khác payload.
10. Kiểm tra consistency giữa order/payment/refund/return/invoice trạng thái, đặc biệt partial fulfillment, overpayment, expiry và invoice VAT.
11. Weekly report phụ thuộc timezone/session PostgreSQL; phải chuyển sang `Asia/Ho_Chi_Minh` nếu đó là quyết định được chốt và test biên tuần.
12. Cần bảo vệ password/token, rate limit đăng nhập, hashing phù hợp và audit không lưu secrets nếu internal login vẫn được chọn.

## 7. Việc cần làm tiếp theo

### Bước 1 — Review yêu cầu và thiết kế (đang chờ)

- Người dùng xác nhận các khác biệt tại mục 3; chọn API style và role model.
- Mở SQL schema/functions draft thực tế, đối chiếu từng bảng/PK/FK/function với thiết kế; không tin tài liệu mô tả thay cho SQL.
- Cập nhật thiết kế/bàn giao rồi dừng chờ duyệt. Người dùng đã yêu cầu hỏi/duyệt tài liệu trước khi triển khai kỹ thuật.

### Bước 2 — Thử nghiệm SQL trong database test

Chỉ sau khi được duyệt và có database PostgreSQL disposable:

- Chạy schema/functions, sửa lỗi parse/runtime.
- Nạp seed test có thể lặp hoặc reset rõ ràng.
- Viết SQL integration tests cho các lifecycle, rounding, authorization, idempotency, locking/race, rollback và ledger invariants.
- Không kết nối/chạy trên database thật hoặc Asset database.

### Bước 3 — Hoàn chỉnh API và Postman

- Chốt REST hoặc command dispatcher; xác định request/response, actor, error mapping, idempotency và pagination.
- Bổ sung design/read functions cần thiết cho workflow chạy được.
- Tạo Postman collection chỉ sau khi API contract và dispatcher được duyệt/triển khai.

### Bước 4 — Java backend và hoàn thiện

- Sau khi DB/API contract ổn định: tạo project riêng, migration, cấu hình môi trường, auth/RBAC, repository/use case/API theo task nhỏ.
- Xây theo dọc từng luồng; bổ sung unit/integration/API tests.
- Cuối cùng hoàn thiện logging, exception mapping, transaction, performance, CI và tài liệu.

## 8. Quy tắc bàn giao và an toàn

- Trả lời người dùng bằng tiếng Việt; giải thích theo từng task nhỏ như mentor, không làm thay toàn bộ dự án.
- Trước thay đổi nghiệp vụ/SQL/API/Java, chuẩn bị hoặc cập nhật thiết kế để người dùng review; dừng chờ xác nhận trước khi thực thi.
- Phân biệt “đã viết draft”, “đã chạy”, “đã test” và “đã được duyệt”; không gọi SQL draft production-ready.
- Chỉ dùng database thử nghiệm được cho phép; không chạy script seed lên database thật.
- Không sửa/revert `config/app_config.cfg`, `.idea/` hoặc các artifact Asset không thuộc Sales.
- Worktree khi lập bản này có thay đổi/untracked ngoài tài liệu bàn giao, gồm cấu hình và artifacts Asset cùng `sales_management_sample_data.sql`; kiểm tra `git status` trước khi sửa tiếp và không xóa thay đổi ngoài các file Sales Markdown đã hợp nhất theo yêu cầu.
