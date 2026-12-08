# Sales Management System (Sales_project)

Hệ thống Quản lý Bán hàng (Sales Management) được xây dựng trên nền tảng **Java 21**, **Spring Boot** và PostgreSQL. Ứng dụng có giao diện web cho khách hàng, nhân viên bán hàng và nhân viên kho.

---

## 1. Tổng quan dự án

Dự án phục vụ nghiệp vụ bán hàng (Online và Offline tại cửa hàng), quản lý kho đa điểm, thanh toán, giao hàng nhiều đợt, hóa đơn VAT theo từng đợt giao, chính sách trả hàng & hoàn tiền và báo cáo doanh thu tuần. Giao diện web hiện tập trung vào luồng MVP: đăng ký/đăng nhập, đặt hàng, xử lý thanh toán thủ công, xuất giao hàng và điều chuyển tồn kho.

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
├── commands/
│   ├── docs/                      # Tài liệu nghiệp vụ và Postman
│   └── sql/                       # Schema, functions và dữ liệu PostgreSQL
├── src/
│   ├── main/
│   │   ├── java/org/example/sales_project/
│   │   │   ├── dispatcher/        # API dispatcher nghiệp vụ
│   │   │   └── web/               # API đăng nhập, cửa hàng, bán hàng, kho
│   │   └── resources/
│   │       ├── db/                # Schema Spring Session JDBC
│   │       ├── static/            # Giao diện web
│   │       └── application.properties
│   └── test/
│       └── java/org/example/sales_project/
├── mvnw.cmd
├── pom.xml
└── README.md
```

---

## 3. Trạng thái hiện tại (Cập nhật 19/11/2026)

- [x] Đã khởi tạo skeleton project Java 21 / Spring Boot độc lập tại `Sales_project`.
- [x] Đã cấu hình Maven dependencies cơ bản (`spring-boot-starter-webmvc`, `spring-boot-starter-data-rest`, `spring-boot-starter-session-jdbc`, `postgresql`, v.v.).
- [x] Đã kiểm tra biên dịch thành công (`mvnw.cmd test-compile` -> `BUILD SUCCESS`).
- [x] Đã sao chép và đồng bộ đầy đủ các script SQL (`sql/`) và tài liệu/collection Postman (`docs/`) vào dự án.
- [x] Đã chốt kiến trúc API: Dispatcher `POST /backProcess` và REST API cho giao diện tại `/api/...`.
- [x] Đã cấu hình datasource PostgreSQL trong `application.properties` và xác minh kết nối HikariCP qua Spring Boot test (`.\mvnw.cmd test` -> `BUILD SUCCESS`).
- [x] Đã kiểm tra trực tiếp CSDL `Sales`: Đã có sẵn **30 bảng**, **24 routines** và dữ liệu mẫu trong schema `sales`.
- [x] **Đã triển khai hoàn chỉnh Dispatcher Controller `POST /backProcess`**:
  - `BackProcessController`, `BackProcessService`, `BackProcessRequest`, `BackProcessResponse`.
  - Tích hợp gọi Stored Procedure `sales.sales_process_command` bằng JDBC với `INOUT REFCURSOR` và tự động quản lý transaction.
  - Sửa lỗi ép kiểu `btrim(p_cursor::text)` trong procedure trên PostgreSQL 18.
  - Vượt qua 100% integration tests (`BackProcessControllerTest`, `BackProcessProcedureTest`, `SalesProjectApplicationTests`).
- [x] Bổ sung API giao diện web, phiên đăng nhập, phân quyền theo vai trò và CSRF token.
- [x] Bổ sung luồng khách hàng, bán hàng, kho và tạo tài khoản nhân viên.
- [x] Tự tạo các bảng Spring Session JDBC còn thiếu trong schema datasource bằng script idempotent.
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

Mở [http://localhost:8080](http://localhost:8080) để dùng giao diện. Người dùng mới đăng ký được cấp vai trò khách hàng; vai trò nhân viên do ADMIN tạo trong mục **Nhân viên**.

Chỉ tạo tài khoản ADMIN trực tiếp trên PostgreSQL, không cấu hình ADMIN qua biến môi trường hay API. Từ PowerShell tại thư mục gốc dự án, chạy wrapper sau; wrapper dùng prompt mật khẩu ẩn của PowerShell và gọi `psql`:
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\commands\sql\create_admin_user.ps1 -HostName localhost -Port 5432 -Username postgres -Database Sales -PsqlPath "C:\Program Files\PostgreSQL\18\bin\psql.exe"
```
Tùy chọn `-ExecutionPolicy Bypass` chỉ áp dụng cho tiến trình PowerShell chạy lệnh này, không đổi policy toàn máy. Thay host, user, database và đường dẫn `psql.exe` nếu cần (cần `psql` phiên bản 18 trở lên). Nhập email, tên hiển thị, rồi nhập mật khẩu hai lần; ký tự mật khẩu không hiển thị. Mật khẩu phải dài 10–72 ký tự. PostgreSQL dùng `pgcrypto` để lưu mật khẩu dạng BCrypt tương thích ứng dụng, không lưu mật khẩu thô. Extension `pgcrypto` và các bảng trong schema `sales` phải sẵn có; người chạy cần quyền tạo extension (quyền `CREATE` trên database). Nếu không có quyền này, nhờ DBA cài `pgcrypto` trước. Role `ADMIN` phải được nạp trong `sales.auth_roles`; script sẽ báo lỗi nếu thiếu role hoặc email đã tồn tại và không ghi đè tài khoản.

Mật khẩu được truyền dưới dạng tham số bind, không ghép vào câu lệnh SQL. Tránh bật ghi giá trị tham số vào log phía PostgreSQL.

Các khoản thanh toán trên giao diện là **ghi nhận thủ công** sau khi nhân viên xác minh tiền đã nhận; ứng dụng chưa tích hợp cổng thanh toán. Database cần có schema và function/dispatcher hiện hành; tài khoản database cần quyền tạo bảng phiên Spring Session khi khởi động lần đầu. Không dùng tài khoản, dữ liệu mẫu hoặc cấu hình database test cho môi trường thật.
