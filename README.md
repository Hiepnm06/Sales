# Sales Management System (Sales_project)

Hệ thống Quản lý Bán hàng (Sales Management) được xây dựng trên nền tảng **Java 21** và **Spring Boot**.

---

## 1. Tổng quan dự án

Dự án này là dịch vụ backend độc lập phục vụ nghiệp vụ bán hàng (Online và Offline tại cửa hàng), quản lý kho đa điểm, thanh toán, giao hàng nhiều đợt, hóa đơn VAT theo từng đợt giao, chính sách trả hàng & hoàn tiền và báo cáo doanh thu tuần.

### Công nghệ chính
- **Ngôn ngữ**: Java 21 (OpenJDK 21.0.2)
- **Framework**: Spring Boot (Maven Starter Parent 4.1.2)
- **Build tool**: Apache Maven (đã tích hợp `mvnw` wrapper)
- **Database**: PostgreSQL 14+ (Schema `sales`)
- **Quản lý phiên bản CSDL dự kiến**: Flyway

---

## 2. Cấu trúc thư mục

```text
Sales_project/
├── .mvn/wrapper/                  # Maven wrapper configuration
├── config/
│   └── app_config.cfg             # File cấu hình ứng dụng bổ sung
├── docs/                          # Tài liệu kỹ thuật, Postman & nghiệp vụ
│   ├── sales_ban_giao.md          # Tài liệu bàn giao nghiệp vụ, baseline & quy tắc
│   ├── sales_thuc_thi.md          # Nhật ký triển khai, danh mục bảng, functions & roadmap
│   ├── sales_management_postman_design.md
│   ├── sales_management_functions_update_design.md
│   └── sales_management.postman_collection.json
├── sql/                           # Toàn bộ script CSDL PostgreSQL (schema sales)
│   ├── sales_management_schema.sql                # DDL 30 bảng schema sales
│   ├── sales_management_functions.sql             # 23 functions + 1 dispatcher procedure
│   ├── sales_management_sample_data.sql           # Dữ liệu mẫu seed
│   ├── sales_management_migrate_legacy_names.sql  # Script migration đổi tên legacy
│   └── sales_management_drop_functions.sql       # Script dọn dẹp functions cũ
├── src/
│   ├── main/
│   │   ├── java/org/example/sales_project/
│   │   │   └── SalesProjectApplication.java       # Main class khởi chạy Spring Boot
│   │   └── resources/
│   │       ├── application.properties             # Cấu hình datasource & runtime
│   │       ├── static/
│   │       └── templates/
│   └── test/
│       └── java/org/example/sales_project/
│           └── SalesProjectApplicationTests.java
├── HELP.md                        # Spring Boot default help guide
├── mvnw / mvnw.cmd                # Maven wrapper script
├── pom.xml                        # Maven dependencies & build configuration
└── README.md                      # Tài liệu tổng quan dự án
```

---

## 3. Trạng thái hiện tại (Cập nhật 19/11/2026)

- [x] Đã khởi tạo skeleton project Java 21 / Spring Boot độc lập tại `Sales_project`.
- [x] Đã cấu hình Maven dependencies cơ bản (`spring-boot-starter-webmvc`, `spring-boot-starter-data-rest`, `spring-boot-starter-session-jdbc`, `postgresql`, v.v.).
- [x] Đã kiểm tra biên dịch thành công (`mvnw.cmd test-compile` -> `BUILD SUCCESS`).
- [x] Đã sao chép và đồng bộ đầy đủ các script SQL (`sql/`) và tài liệu/collection Postman (`docs/`) vào dự án.
- [x] Đã chốt kiến trúc API: **Hỗ trợ cả hai phong cách** (Dispatcher `POST /backProcess` và RESTful API chuẩn `/api/v1/...`).
- [x] Đã cấu hình datasource PostgreSQL trong `application.properties` và xác minh kết nối HikariCP qua Spring Boot test (`.\mvnw.cmd test` -> `BUILD SUCCESS`).
- [x] Đã kiểm tra trực tiếp CSDL `Sales`: Đã có sẵn **30 bảng**, **24 routines** và dữ liệu mẫu trong schema `sales`.
- [x] **Đã triển khai hoàn chỉnh Dispatcher Controller `POST /backProcess`**:
  - `BackProcessController`, `BackProcessService`, `BackProcessRequest`, `BackProcessResponse`.
  - Tích hợp gọi Stored Procedure `sales.sales_process_command` bằng JDBC với `INOUT REFCURSOR` và tự động quản lý transaction.
  - Sửa lỗi ép kiểu `btrim(p_cursor::text)` trong procedure trên PostgreSQL 18.
  - Vượt qua 100% integration tests (`BackProcessControllerTest`, `BackProcessProcedureTest`, `SalesProjectApplicationTests`).
- [ ] Xây dựng các tầng RESTful Controllers (`/api/v1/...`) kết hợp Entity/Repository/Service.
- [ ] Tích hợp Flyway migration quản lý phiên bản CSDL và mở rộng thêm integration tests.

---

## 4. Tài liệu chi tiết

- Đọc quy tắc nghiệp vụ, các quyết định baseline đã chốt và yêu cầu logic: [docs/sales_ban_giao.md](file:///C:/Ttap/Sales_spring/Sales_project/docs/sales_ban_giao.md)
- Đọc danh mục 30 bảng, 23 Stored Functions, 1 Procedure và nhật ký triển khai: [docs/sales_thuc_thi.md](file:///C:/Ttap/Sales_spring/Sales_project/docs/sales_thuc_thi.md)

---

## 5. Hướng dẫn biên dịch và kiểm thử

Biên dịch dự án:
```powershell
.\mvnw.cmd clean test-compile
```

Khởi chạy ứng dụng (sau khi đã cấu hình datasource trong `application.properties`):
```powershell
.\mvnw.cmd spring-boot:run
```
