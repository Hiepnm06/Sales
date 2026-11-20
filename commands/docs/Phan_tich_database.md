# **Phân tích chi tiết Database bán hàng PostgreSQL**

Tôi đã đọc cấu trúc database bạn gửi. Đây là một database quản lý bán hàng tương đối đầy đủ, được thiết kế trên **PostgreSQL**, không chỉ phục vụ việc tạo đơn hàng mà còn quản lý kho, giá bán, khuyến mãi, thanh toán, giao hàng, hóa đơn, trả hàng và hoàn tiền.

Tôi sẽ giải thích theo góc nhìn của một Backend Developer: không chỉ nói bảng dùng để làm gì mà còn giải thích:

1. Chức năng và nhiệm vụ của từng bảng.
2. Ý nghĩa của từng cột trong bảng.
3. Các bảng liên kết với nhau như thế nào.
4. Luồng nghiệp vụ thực tế khi khách hàng mua hàng.
5. Backend cần xử lý những gì khi thực hiện từng nghiệp vụ.
6. Những điểm cần chú ý khi bạn tự xây dựng một dự án bán hàng tương tự.

# **PHẦN 1. Tổng quan kiến trúc database**

Database có **34 bảng**, có thể chia thành 10 nhóm nghiệp vụ chính.

## **Sơ đồ các nhóm chức năng**

**1. Tài khoản và phân quyền**

`auth_users` · `auth_roles` · `auth_user_roles`

**2. Khách hàng và địa chỉ**

`customers` · `customers_addresses`

**3. Cửa hàng và kho**

`locations`

**4. Sản phẩm và giá bán**

`products_categories` · `products` · `products_prices`

**5. Thuế và khuyến mãi**

`products_tax_categories` · `products_tax_rates` · `promotions` · `promotions_products`

**6. Đơn hàng**

`sales_orders` · `sales_order_items` · `sales_order_status_history`

**7. Quản lý tồn kho**

`inventory_balances` · `inventory_reservations` · `inventory_movements`

**8. Giao hàng và điều chuyển kho**

`fulfillments` · `fulfillments_items` · `stock_transfers` · `stock_transfers_items`

**9. Thanh toán và hoàn trả**

`payments` · `returns` · `returns_items` · `refunds`

**10. Hóa đơn**

`invoices` · `invoices_items` · `invoices_tax_summaries`

Điểm quan trọng: Database này được thiết kế theo hướng một hệ thống bán hàng có thể vận hành nhiều cửa hàng và nhiều kho.

Ví dụ:

- Cửa hàng A có 100 chiếc điện thoại.
- Cửa hàng B có 50 chiếc điện thoại.
- Kho tổng có 500 chiếc điện thoại.
- Khách hàng đặt mua 120 chiếc.
- Hệ thống phải xác định lấy hàng từ đâu, giữ hàng ở đâu, giao hàng thế nào và cập nhật tồn kho ra sao.

Đây là lý do database có nhiều bảng liên quan đến kho, đặt giữ hàng và giao nhận.

# **PHẦN 2. Giải thích chi tiết từng bảng và từng cột**

## **Nhóm 1. Tài khoản và phân quyền**

### **1. Bảng&#x20;**`auth_users`

**Chức năng:** Lưu thông tin tài khoản người dùng được phép đăng nhập vào hệ thống.

Ví dụ: Quản trị viên, nhân viên bán hàng, nhân viên kho, kế toán.

| Cột             | Ý nghĩa                                                       |
| --------------- | ------------------------------------------------------------- |
| `user_id`       | ID duy nhất của tài khoản. Tự động tăng.                      |
| `email`         | Email đăng nhập. Không được trùng nhau.                       |
| `password_hash` | Mật khẩu đã được mã hóa dạng hash, không lưu mật khẩu gốc.    |
| `display_name`  | Tên hiển thị của người dùng.                                  |
| `is_active`     | Trạng thái tài khoản: `true` đang hoạt động, `false` bị khóa. |
| `created_at`    | Thời điểm tạo tài khoản.                                      |

**Ví dụ dữ liệu:**

| user_id | email               | password_hash | display_name | is_active |
| ------- | ------------------- | ------------- | ------------ | --------- |
| 1       | admin\@gmail.com    | $2b$...       | Admin        | true      |
| 2       | nhanvien\@gmail.com | $2b$...       | Nguyễn Văn A | true      |
| 3       | kho\@gmail.com      | $2b$...       | Trần Văn B   | true      |

`password_hash` thường chứa kết quả BCrypt hoặc một thuật toán hash mật khẩu an toàn khác.

**Nghiệp vụ Backend:**

- Đăng ký tài khoản.
- Đăng nhập.
- Kiểm tra tài khoản có bị khóa không.
- Kiểm tra mật khẩu.
- Xác thực người dùng trước khi cho phép gọi API.

### **2. Bảng&#x20;**`auth_roles`

**Chức năng:** Lưu danh sách các vai trò trong hệ thống.

| Cột         | Ý nghĩa                                          |
| ----------- | ------------------------------------------------ |
| `role_id`   | ID vai trò.                                      |
| `role_code` | Mã vai trò, ví dụ `ADMIN`, `SALES`, `WAREHOUSE`. |
| `role_name` | Tên hiển thị của vai trò.                        |

Ví dụ:

| role_id | role_code  | role_name          |
| ------- | ---------- | ------------------ |
| 1       | ADMIN      | Quản trị viên      |
| 2       | SALES      | Nhân viên bán hàng |
| 3       | WAREHOUSE  | Nhân viên kho      |
| 4       | ACCOUNTANT | Kế toán            |

### **3. Bảng&#x20;**`auth_user_roles`

**Chức năng:** Liên kết tài khoản với vai trò.

| Cột       | Ý nghĩa                                |
| --------- | -------------------------------------- |
| `user_id` | ID tài khoản, tham chiếu `auth_users`. |
| `role_id` | ID vai trò, tham chiếu `auth_roles`.   |

Bảng này có khóa chính kết hợp `(user_id, role_id)`.

Tại sao cần bảng này?

Vì một tài khoản có thể có nhiều vai trò và một vai trò có thể được gán cho nhiều tài khoản.

Ví dụ:

| user_id | role_id |
| ------- | ------- |
| 1       | 1       |
| 2       | 2       |
| 2       | 3       |

Tài khoản số 2 vừa là nhân viên bán hàng vừa có quyền nghiệp vụ kho.

**Luồng nghiệp vụ phân quyền:**

1. Người dùng đăng nhập.
2. Backend lấy `user_id`.
3. Truy vấn `auth_user_roles`.
4. Lấy danh sách vai trò từ `auth_roles`.
5. Kiểm tra người dùng có quyền thực hiện API hay không.

## **Nhóm 2. Quản lý khách hàng**

### **4. Bảng&#x20;**`customers`

**Chức năng:** Lưu thông tin khách hàng mua sản phẩm.

| Cột           | Ý nghĩa                                        |
| ------------- | ---------------------------------------------- |
| `customer_id` | ID khách hàng.                                 |
| `user_id`     | ID tài khoản đăng nhập tương ứng, có thể NULL. |
| `full_name`   | Họ tên khách hàng.                             |
| `email`       | Email khách hàng.                              |
| `phone`       | Số điện thoại khách hàng.                      |
| `is_active`   | Khách hàng còn hoạt động hay không.            |
| `created_at`  | Thời điểm tạo hồ sơ khách hàng.                |

**Điểm cần chú ý:**

`user_id` có thể NULL, nghĩa là khách hàng không nhất thiết phải có tài khoản đăng nhập.

Ví dụ:

- Khách mua trực tiếp tại cửa hàng.
- Nhân viên tạo hồ sơ khách hàng.
- Khách mua online và có tài khoản.

Một tài khoản chỉ liên kết tối đa với một hồ sơ khách hàng vì `user_id` có ràng buộc UNIQUE.

### **5. Bảng&#x20;**`customers_addresses`

**Chức năng:** Lưu danh sách địa chỉ giao hàng của khách hàng.

| Cột              | Ý nghĩa                                     |
| ---------------- | ------------------------------------------- |
| `address_id`     | ID địa chỉ.                                 |
| `customer_id`    | ID khách hàng sở hữu địa chỉ.               |
| `recipient_name` | Tên người nhận hàng.                        |
| `phone`          | Số điện thoại người nhận.                   |
| `address_line`   | Địa chỉ chi tiết: số nhà, tên đường, ngõ... |
| `ward`           | Phường/xã.                                  |
| `district`       | Quận/huyện.                                 |
| `province`       | Tỉnh/thành phố.                             |
| `is_default`     | Có phải địa chỉ mặc định không.             |
| `created_at`     | Thời điểm tạo địa chỉ.                      |

Ví dụ:

| address_id | customer_id | recipient_name | phone  | address_line  | ward      | district    | province | is_default |
| ---------- | ----------- | -------------- | ------ | ------------- | --------- | ----------- | -------- | ---------- |
| 1          | 1           | Nguyễn Văn A   | 098... | Số 10 đường X | Dịch Vọng | Cầu Giấy    | Hà Nội   | true       |
| 2          | 1           | Nguyễn Văn A   | 098... | Số 20 đường Y | Mỹ Đình   | Nam Từ Liêm | Hà Nội   | false      |

Một khách hàng có thể có nhiều địa chỉ giao hàng.

**Backend cần xử lý:**

- Thêm địa chỉ.
- Sửa địa chỉ.
- Xóa địa chỉ.
- Lấy danh sách địa chỉ của khách hàng.
- Chọn địa chỉ mặc định.

Lưu ý: Cấu trúc hiện tại chưa có ràng buộc đảm bảo mỗi khách hàng chỉ có một địa chỉ `is_default = true`. Backend cần kiểm soát việc này hoặc bổ sung ràng buộc phù hợp.

## **Nhóm 3. Quản lý cửa hàng và kho**

### **6. Bảng&#x20;**`locations`

**Chức năng:** Quản lý địa điểm lưu trữ hoặc bán sản phẩm.

Một địa điểm có thể là cửa hàng, kho hàng hoặc kết hợp cả hai.

| Cột                   | Ý nghĩa                                       |
| --------------------- | --------------------------------------------- |
| `location_id`         | ID địa điểm.                                  |
| `location_code`       | Mã địa điểm duy nhất.                         |
| `location_name`       | Tên cửa hàng hoặc kho.                        |
| `location_type`       | Loại địa điểm.                                |
| `address_line`        | Địa chỉ chi tiết.                             |
| `province`            | Tỉnh/thành phố.                               |
| `can_hold_stock`      | Có được phép lưu trữ hàng hóa không.          |
| `is_active`           | Địa điểm còn hoạt động không.                 |
| `created_at`          | Thời điểm tạo địa điểm.                       |
| `allocation_priority` | Độ ưu tiên khi hệ thống tự động phân bổ hàng. |

`location_type` chỉ được phép nhận 3 giá trị:

| Giá trị           | Ý nghĩa                     |
| ----------------- | --------------------------- |
| `STORE`           | Cửa hàng.                   |
| `WAREHOUSE`       | Kho hàng.                   |
| `STORE_WAREHOUSE` | Vừa là cửa hàng vừa là kho. |

Ví dụ:

| location_id | location_code | location_name   | location_type | can_hold_stock | allocation_priority |
| ----------- | ------------- | --------------- | ------------- | -------------- | ------------------- |
| 1           | HN_STORE      | Cửa hàng Hà Nội | STORE         | true           | 1                   |
| 2           | HN_WAREHOUSE  | Kho Hà Nội      | WAREHOUSE     | true           | 2                   |
| 3           | HCM_STORE     | Cửa hàng TP.HCM | STORE         | true           | 3                   |

`allocation_priority`**&#x20;hoạt động thế nào?**

Khi khách đặt hàng, hệ thống có thể ưu tiên lấy hàng từ địa điểm có độ ưu tiên nhỏ hơn.

Ví dụ:

- Kho Hà Nội: priority = 1.
- Cửa hàng Hà Nội: priority = 2.
- Kho TP.HCM: priority = 3.

Đây là cơ sở để xây dựng chức năng tự động chọn kho xuất hàng.

Database có tạo index riêng cho các địa điểm đang hoạt động và có thể lưu hàng, phục vụ việc tìm kiếm địa điểm phân bổ tồn kho.

## **Nhóm 4. Quản lý danh mục sản phẩm**

### **7. Bảng&#x20;**`products_categories`

**Chức năng:** Quản lý danh mục sản phẩm, cho phép phân cấp danh mục cha và danh mục con.

Ví dụ:

- Điện tử
  - Điện thoại
  - Laptop
  - Máy tính bảng
- Gia dụng
  - Tủ lạnh
  - Máy giặt

| Cột             | Ý nghĩa                                                               |
| --------------- | --------------------------------------------------------------------- |
| `category_id`   | ID danh mục.                                                          |
| `parent_id`     | ID danh mục cha, tham chiếu chính bảng này. NULL nếu là danh mục gốc. |
| `category_code` | Mã danh mục duy nhất, ví dụ `PHONE`, `LAPTOP`.                        |
| `category_name` | Tên danh mục.                                                         |
| `is_active`     | Danh mục có đang được sử dụng không.                                  |

Ví dụ dữ liệu:

| category_id | parent_id | category_code | category_name |
| ----------- | --------- | ------------- | ------------- |
| 1           | NULL      | ELECTRONIC    | Điện tử       |
| 2           | 1         | PHONE         | Điện thoại    |
| 3           | 1         | LAPTOP        | Laptop        |
| 4           | NULL      | HOUSEHOLD     | Gia dụng      |

**Điểm quan trọng:** `parent_id` là khóa ngoại tự tham chiếu.

Nghĩa là một bản ghi trong bảng có thể tham chiếu đến một bản ghi khác trong chính bảng đó.

Backend có thể dùng cấu trúc này để xây dựng API hiển thị danh mục dạng cây.

### **8. Bảng&#x20;**`products`

Bảng trung tâm của nghiệp vụ sản phẩm

**Chức năng:** Lưu thông tin cơ bản của từng sản phẩm.

| Cột               | Ý nghĩa                                                        |
| ----------------- | -------------------------------------------------------------- |
| `product_id`      | ID duy nhất của sản phẩm, tự động tăng.                        |
| `category_id`     | ID danh mục sản phẩm, liên kết `products_categories`.          |
| `tax_category_id` | ID nhóm thuế của sản phẩm, liên kết `products_tax_categories`. |
| `sku`             | Mã SKU – mã định danh hàng hóa do doanh nghiệp quy ước.        |
| `product_name`    | Tên sản phẩm hiển thị cho người dùng.                          |
| `unit_code`       | Mã đơn vị tính, ví dụ `PCS`, `BOX`, `KG`.                      |
| `is_active`       | Sản phẩm có đang được kinh doanh không.                        |
| `created_at`      | Thời điểm tạo sản phẩm.                                        |

**Giải thích kỹ 3 cột quan trọng:**

**1.&#x20;**`sku`**&#x20;lưu dữ liệu gì?**

SKU (Stock Keeping Unit) là mã riêng để nhận diện một sản phẩm trong quá trình quản lý và bán hàng.

Ví dụ:

| SKU            | Sản phẩm                  |
| -------------- | ------------------------- |
| IP15-128-BLK   | iPhone 15 128GB màu đen   |
| IP15-256-BLU   | iPhone 15 256GB màu xanh  |
| SS-S24-256-BLK | Samsung S24 256GB màu đen |
| LAP-DELL-001   | Laptop Dell mẫu 001       |

SKU giúp doanh nghiệp:

- Phân biệt các sản phẩm.
- Tìm kiếm sản phẩm nhanh.
- Quản lý nhập kho và xuất kho.
- Kiểm kê tồn kho.
- Xử lý đơn hàng.
- Tránh nhầm lẫn sản phẩm khi bán.

Trong database này, `sku` có ràng buộc UNIQUE và NOT NULL. Điều đó có nghĩa là mỗi sản phẩm phải có một SKU và không được trùng SKU với sản phẩm khác.

**2.&#x20;**`product_name`**&#x20;lưu dữ liệu gì?**

Đây là tên đầy đủ của sản phẩm để hiển thị trên website hoặc phần mềm bán hàng.

Ví dụ:

`iPhone 15 128GB màu đen`

Khác với SKU:

- SKU dùng để định danh và quản lý nội bộ.
- Product name dùng để hiển thị, giúp nhân viên và khách hàng nhận biết sản phẩm.

**3.&#x20;**`unit_code`**&#x20;lưu dữ liệu gì?**

Đơn vị tính của sản phẩm.

Ví dụ:

| unit_code | Ý nghĩa   |
| --------- | --------- |
| `PCS`     | Cái/chiếc |
| `BOX`     | Hộp       |
| `KG`      | Kilogram  |
| `M`       | Mét       |
| `SET`     | Bộ        |

Ví dụ sản phẩm bán theo chiếc thì `unit_code = PCS`.

Sản phẩm bán theo cân thì `unit_code = KG`.

**Ví dụ dữ liệu bảng&#x20;**`products`**:**

| product_id | category_id | tax_category_id | sku          | product_name         | unit_code | is_active |
| ---------- | ----------- | --------------- | ------------ | -------------------- | --------- | --------- |
| 1          | 2           | 1               | IP15-128-BLK | iPhone 15 128GB đen  | PCS       | true      |
| 2          | 2           | 1               | IP15-256-BLU | iPhone 15 256GB xanh | PCS       | true      |
| 3          | 3           | 1               | LAP-DELL-001 | Laptop Dell 001      | PCS       | true      |

Lưu ý: Bảng `products` không lưu giá bán trực tiếp. Giá được tách riêng sang `products_prices`.

Đây là thiết kế có chủ đích để quản lý lịch sử thay đổi giá.

### **9. Bảng&#x20;**`products_prices`

**Chức năng:** Lưu lịch sử giá bán của từng sản phẩm, đồng thời hỗ trợ quy trình đề xuất và phê duyệt giá.

| Cột                | Ý nghĩa                                                           |
| ------------------ | ----------------------------------------------------------------- |
| `product_price_id` | ID bản ghi giá.                                                   |
| `product_id`       | ID sản phẩm cần áp dụng giá.                                      |
| `unit_price_vnd`   | Giá bán của một đơn vị sản phẩm, tính bằng VND.                   |
| `valid_from`       | Thời điểm giá bắt đầu có hiệu lực.                                |
| `valid_to`         | Thời điểm giá hết hiệu lực, NULL nếu chưa xác định ngày kết thúc. |
| `approval_status`  | Trạng thái phê duyệt giá.                                         |
| `proposed_by`      | ID người đề xuất giá.                                             |
| `approved_by`      | ID người phê duyệt giá.                                           |
| `approved_at`      | Thời điểm phê duyệt giá.                                          |
| `created_at`       | Thời điểm tạo bản ghi giá.                                        |

`approval_status` có 3 trạng thái:

- `PENDING`: Chờ duyệt.
- `APPROVED`: Đã được duyệt.
- `REJECTED`: Bị từ chối.

Ví dụ:

| product_price_id | product_id | unit_price_vnd | approval_status | proposed_by | approved_by |
| ---------------- | ---------- | -------------- | --------------- | ----------- | ----------- |
| 1                | 1          | 20000000       | APPROVED        | 2           | 1           |
| 2                | 1          | 19000000       | PENDING         | 2           | NULL        |
| 3                | 1          | 21000000       | REJECTED        | 3           | 1           |

**Nghiệp vụ thực tế:**

Nhân viên bán hàng muốn thay đổi giá iPhone từ 20 triệu xuống 19 triệu:

1. Nhân viên tạo bản ghi giá mới.
2. `approval_status = PENDING`.
3. Quản lý xem đề xuất.
4. Nếu đồng ý, cập nhật trạng thái thành `APPROVED`.
5. Lưu `approved_by` và `approved_at`.
6. Giá mới được sử dụng khi đáp ứng điều kiện thời gian hiệu lực.

Điểm cần nhớ: Không nên chỉ lấy bản ghi giá mới nhất theo `created_at`. Backend cần chọn giá đã được duyệt và đang nằm trong khoảng hiệu lực `valid_from` đến `valid_to`.

## **Nhóm 5. Quản lý thuế và khuyến mãi**

### **10. Bảng&#x20;**`products_tax_categories`

**Chức năng:** Quản lý nhóm thuế của sản phẩm.

| Cột               | Ý nghĩa                           |
| ----------------- | --------------------------------- |
| `tax_category_id` | ID nhóm thuế.                     |
| `tax_code`        | Mã nhóm thuế, duy nhất.           |
| `tax_name`        | Tên nhóm thuế.                    |
| `is_active`       | Nhóm thuế còn được sử dụng không. |

Ví dụ:

| tax_category_id | tax_code     | tax_name            | is_active |
| --------------- | ------------ | ------------------- | --------- |
| 1               | VAT_STANDARD | Thuế VAT tiêu chuẩn | true      |
| 2               | VAT_REDUCED  | Thuế VAT giảm       | true      |

### **11. Bảng&#x20;**`products_tax_rates`

**Chức năng:** Lưu mức thuế cụ thể của từng nhóm thuế theo từng khoảng thời gian.

| Cột               | Ý nghĩa                                           |
| ----------------- | ------------------------------------------------- |
| `tax_rate_id`     | ID mức thuế.                                      |
| `tax_category_id` | ID nhóm thuế, liên kết `products_tax_categories`. |
| `rate_percent`    | Phần trăm thuế, ví dụ 10.00 nghĩa là 10%.         |
| `valid_from`      | Thời điểm bắt đầu áp dụng thuế.                   |
| `valid_to`        | Thời điểm hết hiệu lực, NULL nếu chưa xác định.   |
| `created_by`      | ID người tạo mức thuế.                            |
| `created_at`      | Thời điểm tạo bản ghi.                            |

Ví dụ:

| tax_rate_id | tax_category_id | rate_percent | valid_from | valid_to   |
| ----------- | --------------- | ------------ | ---------- | ---------- |
| 1           | 1               | 10.00        | 2026-01-01 | 2026-06-30 |
| 2           | 1               | 8.00         | 2026-07-01 | NULL       |

Ví dụ trên minh họa việc mức thuế có thể thay đổi theo thời gian, không phải khẳng định mức thuế thực tế đang áp dụng.

**Tại sao phải tách&#x20;**`products_tax_categories`**&#x20;và&#x20;**`products_tax_rates`**?**

Vì một nhóm thuế có thể có nhiều mức thuế khác nhau ở các giai đoạn khác nhau.

Nếu chỉ lưu `rate_percent` trong bảng sản phẩm thì khi thuế thay đổi, hệ thống sẽ khó quản lý lịch sử.

### **12. Bảng&#x20;**`promotions`

**Chức năng:** Quản lý chương trình khuyến mãi.

| Cột              | Ý nghĩa                               |
| ---------------- | ------------------------------------- |
| `promotion_id`   | ID chương trình khuyến mãi.           |
| `promotion_code` | Mã chương trình, duy nhất.            |
| `promotion_name` | Tên chương trình.                     |
| `valid_from`     | Thời gian bắt đầu.                    |
| `valid_to`       | Thời gian kết thúc.                   |
| `is_active`      | Chương trình có được kích hoạt không. |
| `created_by`     | ID người tạo chương trình.            |
| `created_at`     | Thời điểm tạo chương trình.           |

Ví dụ:

| promotion_id | promotion_code | promotion_name      | is_active |
| ------------ | -------------- | ------------------- | --------- |
| 1            | SALE2026       | Khuyến mãi cuối năm | true      |
| 2            | SUMMER2026     | Khuyến mãi mùa hè   | true      |

### **13. Bảng&#x20;**`promotions_products`

**Chức năng:** Liên kết chương trình khuyến mãi với các sản phẩm được giảm giá.

| Cột                     | Ý nghĩa                                     |
| ----------------------- | ------------------------------------------- |
| `promotion_id`          | ID chương trình khuyến mãi.                 |
| `product_id`            | ID sản phẩm được khuyến mãi.                |
| `discount_per_unit_vnd` | Số tiền được giảm trên mỗi đơn vị sản phẩm. |

Ví dụ:

Chương trình SALE2026 giảm 500.000 đồng cho iPhone 15.

| promotion_id | product_id | discount_per_unit_vnd |
| ------------ | ---------- | --------------------- |
| 1            | 1          | 500000                |

Nếu khách mua 2 chiếc:

- Giá gốc: 20.000.000 đồng/chiếc.
- Giảm giá: 500.000 đồng/chiếc.
- Tiền giảm: 1.000.000 đồng.
- Tiền hàng sau giảm: 39.000.000 đồng.

Lưu ý: Database hiện tại mô tả khuyến mãi theo số tiền giảm trên mỗi đơn vị sản phẩm, chưa có cột lưu phần trăm giảm giá hoặc mã giảm giá cấp toàn đơn.

# **PHẦN 3. Nghiệp vụ đơn hàng**

Đây là phần quan trọng nhất khi bạn làm Backend Developer cho dự án bán hàng.

## **14. Bảng&#x20;**`sales_orders`

Bảng chính quản lý đơn hàng

**Chức năng:** Lưu thông tin tổng quan của một đơn hàng.

Ví dụ: Khách hàng đặt mua 2 chiếc iPhone và 1 chiếc laptop.

| Cột                         | Ý nghĩa                                                       |
| --------------------------- | ------------------------------------------------------------- |
| `order_id`                  | ID đơn hàng.                                                  |
| `order_number`              | Mã đơn hàng hiển thị, ví dụ `ORD-2026-00001`.                 |
| `channel`                   | Kênh bán hàng: `STORE` hoặc `ONLINE`.                         |
| `customer_id`               | ID khách hàng. Có thể NULL.                                   |
| `created_by`                | ID nhân viên tạo đơn.                                         |
| `order_status`              | Trạng thái xử lý đơn hàng.                                    |
| `payment_status`            | Trạng thái thanh toán.                                        |
| `opened_at`                 | Thời điểm mở đơn.                                             |
| `confirmed_at`              | Thời điểm xác nhận đơn.                                       |
| `expires_at`                | Thời điểm đơn hết hạn.                                        |
| `estimated_net_vnd`         | Tổng tiền hàng ước tính sau giảm giá, chưa VAT.               |
| `estimated_vat_vnd`         | Tổng VAT ước tính.                                            |
| `estimated_total_vnd`       | Tổng tiền ước tính gồm VAT.                                   |
| `invoiced_total_vnd`        | Tổng tiền đã được xuất hóa đơn.                               |
| `shipping_address_snapshot` | Bản chụp địa chỉ giao hàng tại thời điểm đặt hàng, lưu JSONB. |
| `customer_note`             | Ghi chú của khách hàng.                                       |
| `created_at`                | Thời điểm tạo đơn.                                            |
| `updated_at`                | Thời điểm cập nhật đơn gần nhất.                              |

**Giải thích các trạng thái đơn hàng:**

| Trạng thái            | Ý nghĩa                                    |
| --------------------- | ------------------------------------------ |
| `DRAFT`               | Đơn đang ở trạng thái nháp, chưa xác nhận. |
| `CONFIRMED`           | Đơn đã được xác nhận.                      |
| `PARTIALLY_FULFILLED` | Đã giao một phần hàng.                     |
| `FULFILLED`           | Đơn đã được thực hiện giao/nhận đầy đủ.    |
| `CANCELLED`           | Đơn đã bị hủy.                             |
| `EXPIRED`             | Đơn đã hết hạn.                            |

**Trạng thái thanh toán:**

| Trạng thái           | Ý nghĩa                 |
| -------------------- | ----------------------- |
| `UNPAID`             | Chưa thanh toán.        |
| `PARTIALLY_PAID`     | Đã thanh toán một phần. |
| `PAID`               | Đã thanh toán đủ.       |
| `OVERPAID`           | Khách thanh toán thừa.  |
| `REFUND_PENDING`     | Đang chờ hoàn tiền.     |
| `PARTIALLY_REFUNDED` | Đã hoàn tiền một phần.  |
| `REFUNDED`           | Đã hoàn tiền.           |

Điều rất quan trọng là `order_status` và `payment_status` là hai trạng thái độc lập.

Ví dụ:

- Đơn hàng đã giao nhưng khách chưa thanh toán: `FULFILLED` + `UNPAID`.
- Đơn đã thanh toán nhưng chưa giao: `CONFIRMED` + `PAID`.

Không được gộp hai trạng thái này thành một.

`shipping_address_snapshot`**&#x20;có tác dụng gì?**

Giả sử khách đặt hàng hôm nay với địa chỉ:

`Số 10, Cầu Giấy, Hà Nội`

Ngày mai khách thay đổi địa chỉ mặc định thành một địa chỉ khác.

Đơn hàng cũ vẫn phải giữ địa chỉ tại thời điểm đặt hàng.

Vì vậy hệ thống lưu một bản sao địa chỉ trong `shipping_address_snapshot`, thay vì chỉ dựa vào địa chỉ hiện tại trong `customers_addresses`.

### **15. Bảng&#x20;**`sales_order_items`

**Chức năng:** Lưu danh sách sản phẩm chi tiết bên trong từng đơn hàng.

Nếu `sales_orders` là phần đầu đơn hàng thì `sales_order_items` là các dòng sản phẩm của đơn hàng đó.

| Cột                     | Ý nghĩa                                        |
| ----------------------- | ---------------------------------------------- |
| `order_item_id`         | ID dòng sản phẩm trong đơn hàng.               |
| `order_id`              | ID đơn hàng, liên kết `sales_orders`.          |
| `product_id`            | ID sản phẩm, liên kết `products`.              |
| `sku_snapshot`          | SKU được lưu lại tại thời điểm đặt hàng.       |
| `product_name_snapshot` | Tên sản phẩm tại thời điểm đặt hàng.           |
| `unit_code_snapshot`    | Đơn vị tính tại thời điểm đặt hàng.            |
| `quantity`              | Số lượng sản phẩm khách mua.                   |
| `unit_price_vnd`        | Giá bán của một đơn vị sản phẩm.               |
| `product_price_id`      | ID bản ghi giá được áp dụng.                   |
| `promotion_id`          | ID chương trình khuyến mãi, có thể NULL.       |
| `discount_per_unit_vnd` | Tiền giảm giá trên mỗi đơn vị.                 |
| `line_discount_vnd`     | Tổng tiền giảm giá của dòng sản phẩm.          |
| `line_net_vnd`          | Thành tiền sau giảm giá, chưa VAT.             |
| `tax_rate_id`           | ID mức thuế được áp dụng.                      |
| `vat_rate_snapshot`     | Phần trăm VAT được lưu tại thời điểm đặt hàng. |
| `estimated_vat_vnd`     | Tiền VAT ước tính của dòng sản phẩm.           |
| `created_at`            | Thời điểm tạo dòng đơn hàng.                   |

**Ví dụ dữ liệu:**

Khách mua 2 chiếc iPhone, giá 20 triệu/chiếc, được giảm 500.000 đồng/chiếc.

| Cột                     | Giá trị    |
| ----------------------- | ---------- |
| `quantity`              | 2          |
| `unit_price_vnd`        | 20.000.000 |
| `discount_per_unit_vnd` | 500.000    |
| `line_discount_vnd`     | 1.000.000  |
| `line_net_vnd`          | 39.000.000 |
| `vat_rate_snapshot`     | 10.00      |
| `estimated_vat_vnd`     | 3.900.000  |

Cách tính minh họa:

\\[ \text{line discount}=2\times500.000=1.000.000 \\]

\\[ \text{line net}=2\times20.000.000-1.000.000 \\]

\\[ \text{VAT}=39.000.000\times10\\%=3.900.000 \\]

\\[ \text{Tổng}=42.900.000 \\]

**Tại sao phải có các cột&#x20;**`sku_snapshot`**,&#x20;**`product_name_snapshot`**?**

Giả sử hôm nay sản phẩm có tên:

`iPhone 15 128GB màu đen`

Sau đó doanh nghiệp đổi tên thành:

`Apple iPhone 15 128GB Black`.

Nếu đơn hàng cũ chỉ tham chiếu đến `products.product_name`, khi xem lại lịch sử đơn hàng có thể xuất hiện tên mới.

Vì vậy, hệ thống lưu thông tin snapshot để bảo toàn dữ liệu tại thời điểm giao dịch.

Đây là một kỹ thuật rất quan trọng trong thiết kế database bán hàng.

### **16. Bảng&#x20;**`sales_order_status_history`

**Chức năng:** Lưu lịch sử thay đổi trạng thái của đơn hàng.

| Cột             | Ý nghĩa                                  |
| --------------- | ---------------------------------------- |
| `history_id`    | ID bản ghi lịch sử.                      |
| `order_id`      | ID đơn hàng.                             |
| `old_status`    | Trạng thái cũ, có thể NULL lúc khởi tạo. |
| `new_status`    | Trạng thái mới.                          |
| `changed_by`    | ID người thực hiện thay đổi.             |
| `change_reason` | Lý do thay đổi trạng thái.               |
| `changed_at`    | Thời điểm thay đổi.                      |

Ví dụ:

| history_id | order_id | old_status          | new_status          | change_reason  |
| ---------- | -------- | ------------------- | ------------------- | -------------- |
| 1          | 1        | NULL                | DRAFT               | Tạo đơn hàng   |
| 2          | 1        | DRAFT               | CONFIRMED           | Khách xác nhận |
| 3          | 1        | CONFIRMED           | PARTIALLY_FULFILLED | Giao một phần  |
| 4          | 1        | PARTIALLY_FULFILLED | FULFILLED           | Đã giao đủ     |

Bảng này giúp:

- Theo dõi quá trình xử lý đơn.
- Biết ai đã thay đổi trạng thái.
- Xác định thời gian thay đổi.
- Hỗ trợ kiểm tra khi có tranh chấp.

# **PHẦN 4. Nghiệp vụ quản lý kho**

Đây là phần khá phức tạp và rất đáng học vì nó thể hiện tư duy Backend trong một hệ thống thực tế.

## **17. Bảng&#x20;**`inventory_balances`

**Chức năng:** Lưu số lượng tồn kho hiện tại của từng sản phẩm tại từng địa điểm.

| Cột            | Ý nghĩa                                          |
| -------------- | ------------------------------------------------ |
| `product_id`   | ID sản phẩm.                                     |
| `location_id`  | ID cửa hàng hoặc kho.                            |
| `on_hand_qty`  | Tổng số lượng hàng thực tế đang có tại địa điểm. |
| `reserved_qty` | Số lượng hàng đang được giữ cho các đơn hàng.    |
| `updated_at`   | Thời điểm cập nhật tồn kho gần nhất.             |

Khóa chính là `(product_id, location_id)`.

Nghĩa là một sản phẩm tại một địa điểm chỉ có một bản ghi tồn kho.

**Ví dụ:**

| product_id | location_id | on_hand_qty | reserved_qty |
| ---------- | ----------- | ----------- | ------------ |
| 1          | 1           | 100         | 20           |
| 1          | 2           | 50          | 10           |
| 2          | 1           | 200         | 30           |

Sản phẩm số 1:

- Cửa hàng 1 có 100 chiếc.
- Đang giữ 20 chiếc.
- Có thể bán thêm 80 chiếc.

Công thức:

\\[ \text{Available}=\text{on hand}-\text{reserved} \\]

\\[ 100-20=80 \\]

**Phân biệt 3 khái niệm:**

- `on_hand_qty`: Hàng thực tế đang có.
- `reserved_qty`: Hàng đã được giữ cho đơn hàng.
- Available quantity: Hàng còn có thể bán.

Lưu ý: Available quantity là giá trị có thể tính từ hai cột đầu, không phải một cột trong bảng.

## **18. Bảng&#x20;**`inventory_reservations`

**Chức năng:** Quản lý số lượng hàng được giữ lại để phục vụ đơn hàng.

Ví dụ:

Khách đặt mua 10 chiếc iPhone.

Hệ thống chưa giao ngay nhưng cần giữ 10 chiếc đó để không bán cho người khác.

| Cột                  | Ý nghĩa                                         |
| -------------------- | ----------------------------------------------- |
| `reservation_id`     | ID lần giữ hàng.                                |
| `order_item_id`      | Dòng sản phẩm trong đơn hàng cần giữ hàng.      |
| `location_id`        | Địa điểm giữ hàng.                              |
| `reserved_qty`       | Tổng số lượng hàng đã giữ.                      |
| `fulfilled_qty`      | Số lượng đã được xuất/giao.                     |
| `released_qty`       | Số lượng đã được giải phóng, không còn giữ nữa. |
| `expires_at`         | Thời điểm hết hạn giữ hàng.                     |
| `reservation_status` | Trạng thái giữ hàng.                            |
| `created_at`         | Thời điểm tạo bản ghi giữ hàng.                 |

Các trạng thái:

| Trạng thái | Ý nghĩa                           |
| ---------- | --------------------------------- |
| `ACTIVE`   | Đang giữ hàng.                    |
| `PARTIAL`  | Đã thực hiện một phần.            |
| `CONSUMED` | Đã sử dụng hết số lượng giữ hàng. |
| `RELEASED` | Đã giải phóng hàng giữ.           |

Ví dụ:

Khách đặt 10 chiếc:

- `reserved_qty = 10`
- `fulfilled_qty = 4`
- `released_qty = 0`

Có nghĩa là đã giao 4 chiếc và còn 6 chiếc đang được giữ.

Nếu khách hủy 6 chiếc còn lại:

- `reserved_qty = 10`
- `fulfilled_qty = 4`
- `released_qty = 6`

Đây là cơ chế rất quan trọng để tránh tình trạng bán vượt quá tồn kho.

## **19. Bảng&#x20;**`inventory_movements`

Bảng lịch sử biến động kho

**Chức năng:** Ghi nhận mọi sự thay đổi số lượng hàng hóa trong kho.

| Cột              | Ý nghĩa                          |
| ---------------- | -------------------------------- |
| `movement_id`    | ID giao dịch kho.                |
| `product_id`     | ID sản phẩm bị thay đổi tồn kho. |
| `location_id`    | ID địa điểm xảy ra biến động.    |
| `quantity_delta` | Số lượng tăng hoặc giảm.         |
| `movement_type`  | Loại biến động kho.              |
| `source_type`    | Loại nghiệp vụ gây ra biến động. |
| `source_id`      | ID bản ghi nghiệp vụ nguồn.      |
| `created_by`     | ID người thực hiện.              |
| `created_at`     | Thời điểm ghi nhận biến động.    |

Các loại biến động:

| `movement_type`  | Ý nghĩa                           |
| ---------------- | --------------------------------- |
| `OPENING`        | Nhập số dư tồn kho ban đầu.       |
| `ADJUSTMENT`     | Điều chỉnh tồn kho.               |
| `FULFILLMENT`    | Xuất kho để giao hàng.            |
| `TRANSFER_OUT`   | Xuất hàng để chuyển kho.          |
| `TRANSFER_IN`    | Nhập hàng từ kho khác chuyển đến. |
| `RETURN_RESTOCK` | Nhập lại hàng khách trả về.       |

`quantity_delta`**&#x20;hoạt động như thế nào?**

Ví dụ:

| movement_type  | quantity_delta | Ý nghĩa                     |
| -------------- | -------------- | --------------------------- |
| OPENING        | +100           | Nhập ban đầu 100 chiếc.     |
| FULFILLMENT    | -10            | Xuất 10 chiếc bán hàng.     |
| RETURN_RESTOCK | +2             | Nhập lại 2 chiếc khách trả. |
| ADJUSTMENT     | -1             | Điều chỉnh giảm 1 chiếc.    |

**Điểm rất quan trọng trong database:**

Có comment:

`Append-only audit ledger for stock changes; never update/delete posted movements.`

Điều này có nghĩa là `inventory_movements` được thiết kế như một sổ nhật ký biến động kho:

- Đã ghi nhận giao dịch thì không sửa.
- Không xóa giao dịch cũ.
- Nếu ghi sai, cần ghi nhận giao dịch điều chỉnh để bù trừ.

Tại sao?

Vì nếu nhân viên xóa lịch sử xuất kho thì doanh nghiệp sẽ không thể kiểm tra được hàng hóa đã đi đâu.

Ngoài ra, comment ở `inventory_balances` cho biết đây là bảng lưu số dư tồn kho phục vụ giao dịch và phải được cập nhật đồng thời với `inventory_movements`.

Đây là hai bảng có vai trò khác nhau:

| Bảng                  | Nhiệm vụ                                          |
| --------------------- | ------------------------------------------------- |
| `inventory_balances`  | Biết hiện tại còn bao nhiêu hàng.                 |
| `inventory_movements` | Biết hàng đã tăng giảm như thế nào trong quá khứ. |

# **PHẦN 5. Giao hàng và điều chuyển kho**

## **20. Bảng&#x20;**`fulfillments`

**Chức năng:** Quản lý một lần thực hiện giao hoặc bàn giao hàng của đơn hàng.

Một đơn hàng có thể được giao nhiều lần, từ nhiều địa điểm khác nhau.

| Cột                  | Ý nghĩa                               |
| -------------------- | ------------------------------------- |
| `fulfillment_id`     | ID lần giao hàng.                     |
| `order_id`           | ID đơn hàng.                          |
| `location_id`        | Địa điểm xuất hàng.                   |
| `fulfillment_type`   | Hình thức giao hàng.                  |
| `fulfillment_status` | Trạng thái giao hàng.                 |
| `tracking_number`    | Mã vận đơn.                           |
| `dispatched_at`      | Thời điểm xuất hàng/bắt đầu bàn giao. |
| `delivered_at`       | Thời điểm giao hàng thành công.       |
| `created_by`         | ID nhân viên tạo lần giao hàng.       |

`fulfillment_type`:

- `DELIVERY`: Giao hàng.
- `STORE_HANDOVER`: Khách nhận hàng trực tiếp tại cửa hàng.

`fulfillment_status`:

- `DISPATCHED`: Đã xuất hàng/bàn giao cho quá trình giao.
- `DELIVERED`: Đã giao thành công.
- `CANCELLED`: Đã hủy lần giao.

Ví dụ:

Đơn hàng có 10 sản phẩm, kho Hà Nội giao 6 sản phẩm, cửa hàng Hà Nội giao 4 sản phẩm.

Hệ thống có thể tạo 2 bản ghi `fulfillments`.

## **21. Bảng&#x20;**`fulfillments_items`

**Chức năng:** Lưu các sản phẩm cụ thể được giao trong từng lần giao hàng.

| Cột                   | Ý nghĩa                           |
| --------------------- | --------------------------------- |
| `fulfillment_item_id` | ID dòng sản phẩm giao hàng.       |
| `fulfillment_id`      | ID lần giao hàng.                 |
| `order_item_id`       | ID dòng sản phẩm trong đơn hàng.  |
| `quantity`            | Số lượng được giao trong lần này. |

Ví dụ:

Đơn hàng mua 10 chiếc iPhone:

| fulfillment_id | order_item_id | quantity |
| -------------- | ------------- | -------- |
| 1              | 1             | 6        |
| 2              | 1             | 4        |

Tổng cộng đã giao 10 chiếc.

Ràng buộc UNIQUE `(fulfillment_id, order_item_id)` đảm bảo một dòng sản phẩm của đơn hàng không bị ghi trùng trong cùng một lần giao.

## **22. Bảng&#x20;**`stock_transfers`

**Chức năng:** Quản lý phiếu điều chuyển hàng hóa giữa các cửa hàng hoặc kho.

Ví dụ:

Kho Hà Nội chuyển 50 chiếc điện thoại sang cửa hàng Hà Nội.

| Cột                       | Ý nghĩa                        |
| ------------------------- | ------------------------------ |
| `stock_transfer_id`       | ID phiếu điều chuyển.          |
| `transfer_number`         | Mã phiếu điều chuyển duy nhất. |
| `source_location_id`      | Địa điểm xuất hàng.            |
| `destination_location_id` | Địa điểm nhận hàng.            |
| `transfer_status`         | Trạng thái điều chuyển.        |
| `created_by`              | Người tạo phiếu.               |
| `dispatched_by`           | Người xác nhận xuất hàng.      |
| `received_by`             | Người xác nhận nhận hàng.      |
| `created_at`              | Thời điểm tạo phiếu.           |
| `dispatched_at`           | Thời điểm xuất hàng.           |
| `received_at`             | Thời điểm nhận hàng.           |

Các trạng thái:

| Trạng thái   | Ý nghĩa                     |
| ------------ | --------------------------- |
| `DRAFT`      | Phiếu mới tạo, chưa xuất.   |
| `DISPATCHED` | Đã xuất khỏi kho nguồn.     |
| `RECEIVED`   | Địa điểm đích đã nhận hàng. |
| `CANCELLED`  | Phiếu đã hủy.               |

Một ràng buộc quan trọng:

`source_location_id <> destination_location_id`

Nghĩa là không được chuyển hàng từ một địa điểm về chính địa điểm đó.

## **23. Bảng&#x20;**`stock_transfers_items`

**Chức năng:** Lưu danh sách sản phẩm và số lượng cần điều chuyển trong một phiếu.

| Cột                      | Ý nghĩa                  |
| ------------------------ | ------------------------ |
| `stock_transfer_item_id` | ID dòng điều chuyển.     |
| `stock_transfer_id`      | ID phiếu điều chuyển.    |
| `product_id`             | ID sản phẩm được chuyển. |
| `quantity`               | Số lượng cần chuyển.     |

Ví dụ:

Phiếu chuyển hàng `TRF-001`:

| stock_transfer_id | product_id | quantity |
| ----------------- | ---------- | -------- |
| 1                 | 1          | 50       |
| 1                 | 2          | 20       |
| 1                 | 3          | 10       |

Khi phiếu được xác nhận xuất và nhận, hệ thống phải ghi nhận biến động kho tương ứng tại cả địa điểm nguồn và địa điểm đích.

Thông thường:

- Kho nguồn ghi `TRANSFER_OUT` với số lượng âm.
- Kho đích ghi `TRANSFER_IN` với số lượng dương.

# **PHẦN 6. Thanh toán, trả hàng và hoàn tiền**

## **24. Bảng&#x20;**`payments`

**Chức năng:** Lưu thông tin các lần khách hàng thanh toán cho đơn hàng.

| Cột                  | Ý nghĩa                              |
| -------------------- | ------------------------------------ |
| `payment_id`         | ID giao dịch thanh toán.             |
| `order_id`           | ID đơn hàng được thanh toán.         |
| `payment_method`     | Phương thức thanh toán.              |
| `amount_vnd`         | Số tiền thanh toán.                  |
| `payment_status`     | Trạng thái giao dịch.                |
| `idempotency_key`    | Khóa chống ghi nhận trùng giao dịch. |
| `external_reference` | Mã tham chiếu giao dịch bên ngoài.   |
| `received_by`        | ID nhân viên ghi nhận thanh toán.    |
| `received_at`        | Thời điểm ghi nhận thanh toán.       |

`payment_method`:

- `CASH`: Tiền mặt.
- `BANK_TRANSFER`: Chuyển khoản ngân hàng.

`payment_status`:

- `RECEIVED`: Đã ghi nhận tiền.
- `VOIDED`: Giao dịch đã bị vô hiệu hóa.

**Ví dụ:**

Đơn hàng 10 triệu:

- Khách chuyển khoản lần 1: 5 triệu.
- Khách chuyển khoản lần 2: 5 triệu.

Bảng `payments` có thể lưu 2 bản ghi.

| payment_id | order_id | payment_method | amount_vnd | payment_status |
| ---------- | -------- | -------------- | ---------- | -------------- |
| 1          | 1        | BANK_TRANSFER  | 5000000    | RECEIVED       |
| 2          | 1        | BANK_TRANSFER  | 5000000    | RECEIVED       |

Tổng thanh toán là 10 triệu.

`idempotency_key`**&#x20;là gì?**

Đây là một khái niệm Backend rất quan trọng.

Giả sử nhân viên bấm nút thanh toán hai lần hoặc trình duyệt gửi lại request vì mạng chập chờn.

Nếu không kiểm soát, hệ thống có thể ghi nhận tiền hai lần.

`idempotency_key` giúp nhận diện một yêu cầu thanh toán đã được xử lý.

Database có UNIQUE `(order_id, idempotency_key)`, nên cùng một đơn hàng không thể có hai bản ghi sử dụng cùng khóa.

## **25. Bảng&#x20;**`returns`

**Chức năng:** Quản lý yêu cầu trả hàng của khách hàng.

| Cột                | Ý nghĩa                     |
| ------------------ | --------------------------- |
| `return_id`        | ID yêu cầu trả hàng.        |
| `return_number`    | Mã phiếu trả hàng.          |
| `order_id`         | ID đơn hàng ban đầu.        |
| `return_status`    | Trạng thái trả hàng.        |
| `reason`           | Lý do trả hàng.             |
| `return_value_vnd` | Tổng giá trị hàng trả lại.  |
| `requested_by`     | Người tạo yêu cầu trả hàng. |
| `approved_by`      | Người phê duyệt.            |
| `inspected_by`     | Người kiểm tra hàng trả.    |
| `requested_at`     | Thời điểm yêu cầu trả hàng. |
| `approved_at`      | Thời điểm phê duyệt.        |
| `inspected_at`     | Thời điểm kiểm tra.         |
| `completed_at`     | Thời điểm hoàn tất.         |

Các trạng thái:

| Trạng thái  | Ý nghĩa                 |
| ----------- | ----------------------- |
| `REQUESTED` | Khách yêu cầu trả hàng. |
| `APPROVED`  | Được phê duyệt.         |
| `REJECTED`  | Bị từ chối.             |
| `INSPECTED` | Hàng đã được kiểm tra.  |
| `COMPLETED` | Hoàn tất trả hàng.      |
| `CANCELLED` | Yêu cầu bị hủy.         |

Ví dụ:

Khách mua 2 chiếc điện thoại, sau đó muốn trả 1 chiếc vì bị lỗi.

Hệ thống tạo một yêu cầu trả hàng liên kết với đơn hàng ban đầu.

## **26. Bảng&#x20;**`returns_items`

**Chức năng:** Lưu chi tiết các sản phẩm được trả lại.

| Cột                   | Ý nghĩa                                  |
| --------------------- | ---------------------------------------- |
| `return_item_id`      | ID dòng sản phẩm trả hàng.               |
| `return_id`           | ID yêu cầu trả hàng.                     |
| `fulfillment_item_id` | ID dòng sản phẩm đã được giao cho khách. |
| `quantity`            | Số lượng khách trả.                      |
| `return_value_vnd`    | Giá trị tiền của sản phẩm được trả.      |
| `restock_quantity`    | Số lượng đủ điều kiện nhập lại kho.      |
| `inspection_result`   | Kết quả kiểm tra sản phẩm.               |

`inspection_result` có hai giá trị:

- `RESTOCKABLE`: Có thể nhập lại kho.
- `NOT_RESTOCKABLE`: Không thể nhập lại kho.

**Ví dụ:**

Khách trả 2 chiếc điện thoại.

Sau kiểm tra:

- 1 chiếc còn nguyên vẹn, nhập lại kho.
- 1 chiếc bị hỏng, không nhập lại kho.

Dữ liệu:

| quantity | restock_quantity | inspection_result |
| -------- | ---------------- | ----------------- |
| 2        | 1                | NOT_RESTOCKABLE   |

Lưu ý: `inspection_result` là một trường ở cấp dòng trả hàng, không có trạng thái riêng cho từng chiếc. Nếu cần phân loại nhiều kết quả cho từng chiếc trong cùng một dòng thì thiết kế hiện tại cần được mở rộng.

## **27. Bảng&#x20;**`refunds`

**Chức năng:** Quản lý việc hoàn tiền cho khách hàng.

| Cột             | Ý nghĩa                                               |
| --------------- | ----------------------------------------------------- |
| `refund_id`     | ID giao dịch hoàn tiền.                               |
| `order_id`      | ID đơn hàng liên quan.                                |
| `return_id`     | ID yêu cầu trả hàng, có thể NULL.                     |
| `refund_reason` | Lý do hoàn tiền.                                      |
| `refund_method` | Phương thức hoàn tiền.                                |
| `amount_vnd`    | Số tiền cần hoàn.                                     |
| `refund_status` | Trạng thái hoàn tiền.                                 |
| `source_key`    | Khóa định danh nguồn tạo yêu cầu hoàn tiền, duy nhất. |
| `created_by`    | Người tạo yêu cầu hoàn tiền.                          |
| `processed_by`  | Người xử lý hoàn tiền.                                |
| `created_at`    | Thời điểm tạo yêu cầu.                                |
| `processed_at`  | Thời điểm hoàn tất xử lý.                             |

`refund_reason`:

- `ORDER_EXPIRED`: Đơn hàng hết hạn.
- `SALES_RETURN`: Khách trả hàng.
- `OTHER`: Lý do khác.

`refund_method`:

- `CASH`: Hoàn tiền mặt.
- `BANK_TRANSFER`: Hoàn qua chuyển khoản.

`refund_status`:

- `PENDING_METHOD`: Chờ xác định phương thức hoàn tiền.
- `PENDING_PROCESSING`: Chờ xử lý.
- `PROCESSED`: Đã hoàn tiền.
- `CANCELLED`: Đã hủy.

Ví dụ:

Khách đã thanh toán 10 triệu nhưng đơn hàng bị hủy.

Hệ thống tạo yêu cầu hoàn 10 triệu:

| order_id | refund_reason | refund_method | amount_vnd | refund_status |
| -------- | ------------- | ------------- | ---------- | ------------- |
| 1        | ORDER_EXPIRED | BANK_TRANSFER | 10000000   | PROCESSED     |

Điểm đáng chú ý: `source_key` có UNIQUE, giúp ngăn tạo nhiều bản ghi hoàn tiền từ cùng một nguồn nghiệp vụ nếu backend sử dụng khóa nguồn nhất quán.

# **PHẦN 7. Quản lý hóa đơn**

## **28. Bảng&#x20;**`invoices`

**Chức năng:** Lưu thông tin tổng quan hóa đơn được phát hành cho một lần giao hàng.

| Cột                | Ý nghĩa                            |
| ------------------ | ---------------------------------- |
| `invoice_id`       | ID hóa đơn.                        |
| `invoice_number`   | Số hóa đơn duy nhất.               |
| `order_id`         | ID đơn hàng.                       |
| `fulfillment_id`   | ID lần giao hàng liên quan.        |
| `invoice_status`   | Trạng thái hóa đơn.                |
| `currency_code`    | Mã tiền tệ, hiện chỉ cho phép VND. |
| `net_amount_vnd`   | Tổng tiền chưa VAT.                |
| `vat_amount_vnd`   | Tổng tiền VAT.                     |
| `total_amount_vnd` | Tổng tiền gồm VAT.                 |
| `issued_by`        | ID người phát hành hóa đơn.        |
| `issued_at`        | Thời điểm phát hành.               |

`invoice_status`:

- `ISSUED`: Đã phát hành.
- `VOIDED`: Đã hủy hóa đơn.

Điểm đáng chú ý:

`fulfillment_id` có UNIQUE, nghĩa là một lần giao hàng chỉ được liên kết tối đa với một hóa đơn trong thiết kế hiện tại.

## **29. Bảng&#x20;**`invoices_items`

**Chức năng:** Lưu các dòng sản phẩm trên hóa đơn.

| Cột                     | Ý nghĩa                                       |
| ----------------------- | --------------------------------------------- |
| `invoice_item_id`       | ID dòng hóa đơn.                              |
| `invoice_id`            | ID hóa đơn.                                   |
| `fulfillment_item_id`   | ID dòng sản phẩm được giao.                   |
| `product_id`            | ID sản phẩm.                                  |
| `sku_snapshot`          | SKU tại thời điểm phát hành hóa đơn.          |
| `product_name_snapshot` | Tên sản phẩm tại thời điểm phát hành hóa đơn. |
| `unit_code_snapshot`    | Đơn vị tính tại thời điểm phát hành hóa đơn.  |
| `quantity`              | Số lượng được xuất hóa đơn.                   |
| `unit_price_vnd`        | Đơn giá.                                      |
| `discount_vnd`          | Tổng tiền giảm giá.                           |
| `net_amount_vnd`        | Thành tiền chưa VAT.                          |
| `vat_rate_snapshot`     | Phần trăm VAT tại thời điểm phát hành.        |
| `vat_amount_vnd`        | Tiền VAT.                                     |
| `total_amount_vnd`      | Tổng tiền gồm VAT.                            |

Điểm quan trọng:

`fulfillment_item_id` có UNIQUE.

Điều đó giúp tránh việc cùng một dòng giao hàng được đưa vào nhiều hóa đơn khác nhau.

## **30. Bảng&#x20;**`invoices_tax_summaries`

**Chức năng:** Tổng hợp tiền hàng và VAT theo từng mức thuế trên hóa đơn.

| Cột                 | Ý nghĩa                                 |
| ------------------- | --------------------------------------- |
| `invoice_id`        | ID hóa đơn.                             |
| `vat_rate_snapshot` | Mức VAT được áp dụng.                   |
| `net_amount_vnd`    | Tổng tiền chưa VAT thuộc nhóm thuế này. |
| `vat_amount_vnd`    | Tổng tiền VAT thuộc nhóm thuế này.      |

Khóa chính là `(invoice_id, vat_rate_snapshot)`.

Ví dụ hóa đơn có 2 nhóm thuế:

| invoice_id | vat_rate_snapshot | net_amount_vnd | vat_amount_vnd |
| ---------- | ----------------- | -------------- | -------------- |
| 1          | 8.00              | 10000000       | 800000         |
| 1          | 10.00             | 20000000       | 2000000        |

Tổng hóa đơn:

- Tiền hàng: 30 triệu.
- VAT: 2,8 triệu.
- Tổng thanh toán: 32,8 triệu.

Database còn có comment nói rằng VAT được làm tròn theo từng hóa đơn và nhóm thuế; VAT ở từng dòng được phân bổ theo phương pháp *largest remainder* (phần dư lớn nhất).

Đây là một chi tiết kế toán khá nâng cao. Nó giúp tổng VAT của các dòng khớp với VAT tổng hợp theo nhóm thuế sau khi làm tròn.

# **PHẦN 8. Luồng nghiệp vụ tổng thể của hệ thống bán hàng**

Sau khi hiểu chức năng từng bảng, bạn cần hiểu chúng phối hợp với nhau như thế nào.

Đây là phần quan trọng nhất nếu mục tiêu của bạn là tự xây dựng một dự án Backend tương tự.

Tôi sẽ lấy một ví dụ xuyên suốt:

**Khách hàng Nguyễn Văn A mua 2 chiếc iPhone, mỗi chiếc giá 20 triệu đồng, được giảm 500.000 đồng/chiếc. Khách đặt online và chọn giao hàng tận nhà.**

## **1. Luồng tổng thể**

## **Quy trình bán hàng từ đầu đến cuối**

1. **Quản lý sản phẩm**

   Tạo danh mục, sản phẩm, SKU, đơn vị tính, nhóm thuế và giá bán.

   products_categories → products → products_prices
2. **Quản lý khách hàng**

   Khách đăng ký tài khoản hoặc nhân viên tạo hồ sơ, thêm địa chỉ nhận hàng.

   auth_users → customers → customers_addresses
3. **Tạo đơn hàng**

   Khách chọn sản phẩm, số lượng, địa chỉ và khuyến mãi.

   sales_orders → sales_order_items
4. **Kiểm tra và giữ hàng**

   Kiểm tra tồn kho tại các địa điểm, chọn kho và giữ số lượng hàng cho đơn.

   inventory_balances → inventory_reservations
5. **Xác nhận đơn hàng**

   Xác nhận đơn, cập nhật trạng thái và ghi nhận lịch sử.

   sales_orders → sales_order_status_history
6. **Thanh toán**

   Ghi nhận tiền mặt hoặc chuyển khoản.

   payments → sales_orders.payment_status
7. **Xuất kho và giao hàng**

   Xuất hàng, ghi nhận biến động tồn kho và tạo thông tin giao hàng.

   inventory_movements → fulfillments → fulfillments_items
8. **Xuất hóa đơn**

   Tạo hóa đơn và chi tiết thuế.

   invoices → invoices_items → invoices_tax_summaries
9. **Trả hàng và hoàn tiền (nếu có)**

   Tiếp nhận hàng trả, kiểm tra, nhập lại kho nếu đủ điều kiện và hoàn tiền.

   returns → returns_items → refunds

## **2. Chi tiết từng bước Backend xử lý**

### **Bước 1: Nhân viên tạo sản phẩm**

Ví dụ tạo iPhone 15 128GB màu đen.

Backend cần xử lý:

1. Kiểm tra danh mục sản phẩm.
2. Kiểm tra nhóm thuế.
3. Tạo sản phẩm trong `products`.
4. Sinh hoặc kiểm tra SKU không trùng.
5. Tạo giá bán trong `products_prices`.
6. Nếu cần phê duyệt, để trạng thái `PENDING`.

Các bảng liên quan:

- `products_categories`
- `products_tax_categories`
- `products_tax_rates`
- `products`
- `products_prices`

### **Bước 2: Khách hàng đặt hàng**

Khách hàng chọn 2 chiếc iPhone.

Backend thực hiện:

1. Xác định khách hàng từ tài khoản đăng nhập.
2. Kiểm tra sản phẩm còn hoạt động.
3. Lấy giá đã được phê duyệt và còn hiệu lực.
4. Kiểm tra chương trình khuyến mãi.
5. Lấy mức thuế tương ứng.
6. Tính toán số tiền.
7. Tạo đơn hàng.
8. Tạo chi tiết sản phẩm.
9. Lưu snapshot sản phẩm và địa chỉ giao hàng.

Ví dụ dữ liệu:

**Bảng&#x20;**`sales_orders`**:**

| Cột                 | Giá trị        |
| ------------------- | -------------- |
| order_number        | ORD-2026-00001 |
| channel             | ONLINE         |
| customer_id         | 1              |
| order_status        | DRAFT          |
| payment_status      | UNPAID         |
| estimated_net_vnd   | 39.000.000     |
| estimated_vat_vnd   | 3.900.000      |
| estimated_total_vnd | 42.900.000     |

**Bảng&#x20;**`sales_order_items`**:**

| product_id | quantity | unit_price_vnd | discount_per_unit_vnd | line_net_vnd |
| ---------- | -------- | -------------- | --------------------- | ------------ |
| 1          | 2        | 20.000.000     | 500.000               | 39.000.000   |

Lúc này hệ thống mới tạo đơn nháp, chưa có nghĩa là hàng đã được giao hoặc thanh toán thành công.

### **Bước 3: Kiểm tra tồn kho và giữ hàng**

Giả sử:

| Địa điểm        | Tồn thực tế | Đang giữ | Có thể bán |
| --------------- | ----------- | -------- | ---------- |
| Kho Hà Nội      | 100         | 20       | 80         |
| Cửa hàng Hà Nội | 30          | 10       | 20         |

Khách cần 2 chiếc nên hệ thống chọn kho Hà Nội.

Backend cần:

1. Đọc tồn kho từ `inventory_balances`.
2. Kiểm tra số lượng khả dụng.
3. Tránh hai đơn hàng đồng thời giữ cùng một số hàng vượt tồn kho.
4. Tạo bản ghi `inventory_reservations`.
5. Tăng `reserved_qty` trong `inventory_balances`.
6. Xác nhận đơn hàng và ghi lịch sử.

Ví dụ:

`inventory_reservations`:

| order_item_id | location_id | reserved_qty | fulfilled_qty | released_qty | reservation_status |
| ------------- | ----------- | ------------ | ------------- | ------------ | ------------------ |
| 1             | 2           | 2            | 0             | 0            | ACTIVE             |

`inventory_balances`:

| product_id | location_id | on_hand_qty | reserved_qty |
| ---------- | ----------- | ----------- | ------------ |
| 1          | 2           | 100         | 22           |

Tồn thực tế vẫn là 100, nhưng chỉ còn 78 chiếc có thể bán.

**Lưu ý kỹ thuật:** Việc kiểm tra tồn và tăng số lượng giữ hàng cần được thực hiện trong transaction, có cơ chế khóa hoặc cập nhật có điều kiện để tránh overselling (bán vượt tồn kho).

### **Bước 4: Thanh toán**

Khách chuyển khoản 42,9 triệu đồng.

Backend:

1. Nhận yêu cầu ghi nhận thanh toán.
2. Kiểm tra đơn hàng.
3. Kiểm tra số tiền.
4. Kiểm tra `idempotency_key`.
5. Ghi vào `payments`.
6. Cập nhật `payment_status` trong `sales_orders`.

Ví dụ:

| payment_method | amount_vnd | payment_status |
| -------------- | ---------- | -------------- |
| BANK_TRANSFER  | 42900000   | RECEIVED       |

Nếu tổng số tiền đã thanh toán bằng tổng số tiền cần thanh toán thì đơn được đánh dấu `PAID`.

Lưu ý: Database này chỉ mô tả phương thức tiền mặt và chuyển khoản, không có bảng riêng để quản lý tích hợp cổng thanh toán.

### **Bước 5: Xuất hàng và giao hàng**

Khi đơn được phép xuất hàng:

1. Tạo bản ghi `fulfillments`.
2. Tạo chi tiết `fulfillments_items`.
3. Ghi nhận số lượng đã giao vào `inventory_reservations.fulfilled_qty`.
4. Giảm `inventory_balances.on_hand_qty`.
5. Giảm `inventory_balances.reserved_qty`.
6. Tạo `inventory_movements` với loại `FULFILLMENT`.
7. Cập nhật trạng thái giao hàng.
8. Cập nhật trạng thái đơn hàng.

Ví dụ:

Trước khi giao:

- `on_hand_qty = 100`
- `reserved_qty = 22`

Giao 2 chiếc:

- `on_hand_qty = 98`
- `reserved_qty = 20`

Số lượng có thể bán vẫn là 78.

Lý do: Đã giao 2 chiếc thì hàng thực tế giảm 2, nhưng số lượng đang giữ cũng giảm 2.

### **Bước 6: Phát hành hóa đơn**

Sau khi có thông tin giao hàng, hệ thống tạo:

- `invoices`: Thông tin hóa đơn.
- `invoices_items`: Chi tiết sản phẩm.
- `invoices_tax_summaries`: Tổng hợp VAT.

Ví dụ:

| Nội dung            | Số tiền    |
| ------------------- | ---------- |
| Tiền hàng trước VAT | 39.000.000 |
| VAT 10%             | 3.900.000  |
| Tổng tiền           | 42.900.000 |

Một điểm cần chú ý: Schema liên kết hóa đơn với `fulfillment_id`, vì vậy mô hình hiện tại hướng đến phát hành hóa đơn theo từng lần giao hàng, không đơn thuần mỗi đơn hàng chỉ có một hóa đơn.

### **Bước 7: Nếu khách muốn trả hàng**

Giả sử khách trả 1 chiếc iPhone.

Backend xử lý:

1. Khách tạo yêu cầu trả hàng.
2. Tạo `returns`.
3. Tạo `returns_items`.
4. Nhân viên phê duyệt.
5. Nhân viên kiểm tra tình trạng sản phẩm.
6. Xác định sản phẩm có được nhập lại kho không.
7. Nếu đủ điều kiện, ghi `inventory_movements` với `RETURN_RESTOCK`.
8. Tạo `refunds` nếu cần hoàn tiền.
9. Cập nhật trạng thái hoàn tiền và thanh toán.

Đặc biệt, không phải sản phẩm nào khách trả cũng được nhập lại kho. Đây là lý do có `restock_quantity` và `inspection_result`.

# **PHẦN 9. Quan hệ giữa các bảng (Database Relationships)**

Bạn cần hiểu khóa chính (PK), khóa ngoại (FK), quan hệ một-nhiều và nhiều-nhiều.

## **1. Các quan hệ quan trọng**

| Bảng cha              | Bảng con                     | Quan hệ |
| --------------------- | ---------------------------- | ------- |
| `auth_users`          | `auth_user_roles`            | 1-N     |
| `auth_roles`          | `auth_user_roles`            | 1-N     |
| `auth_users`          | `customers`                  | 1-0/1   |
| `customers`           | `customers_addresses`        | 1-N     |
| `products_categories` | `products`                   | 1-N     |
| `products_categories` | `products_categories`        | Cha-con |
| `products`            | `products_prices`            | 1-N     |
| `products`            | `sales_order_items`          | 1-N     |
| `sales_orders`        | `sales_order_items`          | 1-N     |
| `sales_orders`        | `sales_order_status_history` | 1-N     |
| `products`            | `inventory_balances`         | 1-N     |
| `locations`           | `inventory_balances`         | 1-N     |
| `sales_order_items`   | `inventory_reservations`     | 1-N     |
| `products`            | `inventory_movements`        | 1-N     |
| `locations`           | `inventory_movements`        | 1-N     |
| `sales_orders`        | `fulfillments`               | 1-N     |
| `fulfillments`        | `fulfillments_items`         | 1-N     |
| `sales_orders`        | `payments`                   | 1-N     |
| `sales_orders`        | `returns`                    | 1-N     |
| `returns`             | `returns_items`              | 1-N     |
| `sales_orders`        | `refunds`                    | 1-N     |
| `fulfillments`        | `invoices`                   | 1-0/1   |
| `invoices`            | `invoices_items`             | 1-N     |
| `invoices`            | `invoices_tax_summaries`     | 1-N     |

Một số quan hệ đáng chú ý:

- `products` và `promotions` là quan hệ nhiều-nhiều thông qua `promotions_products`.
- `auth_users` và `auth_roles` là quan hệ nhiều-nhiều thông qua `auth_user_roles`.
- `products` và `locations` là quan hệ nhiều-nhiều về tồn kho thông qua `inventory_balances`.

## **2. Sơ đồ quan hệ nghiệp vụ cốt lõi**

## **Quan hệ sản phẩm và đơn hàng**

**products**

Thông tin sản phẩm

**products_prices**

Lịch sử giá

**promotions_products**

Khuyến mãi

**sales_order_items**

Chi tiết sản phẩm của đơn hàng

**sales_orders**

Thông tin tổng quan đơn hàng

**payments**

Thanh toán

**fulfillments**

Giao hàng

**invoices**

Hóa đơn và chi tiết hóa đơn

Sơ đồ minh họa các liên kết nghiệp vụ chính, không phải sơ đồ đầy đủ mọi khóa ngoại.

# **PHẦN 10. Những điểm thiết kế Backend đáng chú ý**

Đọc database không chỉ là biết bảng có gì. Bạn cần nhận ra người thiết kế đã giải quyết những vấn đề nghiệp vụ nào.

Dưới đây là những điểm tôi đánh giá bạn nên học kỹ.

## **1. Vì sao tách thông tin sản phẩm và giá bán?**

Không lưu `price` trực tiếp trong `products` mà tạo bảng `products_prices`.

Lợi ích:

- Theo dõi lịch sử thay đổi giá.
- Quản lý người đề xuất giá.
- Quản lý người phê duyệt giá.
- Có thể lên lịch áp dụng giá mới.
- Truy xuất giá đã áp dụng cho đơn hàng cũ.

Đây là cách thiết kế phù hợp với hệ thống cần kiểm soát thay đổi giá.

## **2. Vì sao cần snapshot?**

Database có nhiều cột dạng:

- `sku_snapshot`
- `product_name_snapshot`
- `unit_code_snapshot`
- `vat_rate_snapshot`
- `shipping_address_snapshot`

Mục đích là giữ lại dữ liệu tại thời điểm phát sinh giao dịch.

Ví dụ: Sau khi bán hàng, tên sản phẩm, giá bán hoặc địa chỉ khách hàng thay đổi thì thông tin đơn hàng cũ vẫn phải được giữ nguyên.

Bạn nên học kỹ kỹ thuật này vì nó xuất hiện rất nhiều trong hệ thống thương mại điện tử, kế toán và quản lý bán hàng.

## **3. Vì sao cần&#x20;**`inventory_balances`**&#x20;và&#x20;**`inventory_movements`**?**

Đây là mô hình quản lý tồn kho gồm:

- Bảng số dư hiện tại.
- Bảng lịch sử biến động.

Không nên chỉ có một bảng tồn kho rồi cập nhật số lượng liên tục mà không lưu lịch sử.

Với thiết kế này, hệ thống có thể vừa truy vấn tồn kho nhanh vừa kiểm tra lịch sử nhập xuất.

## **4. Vì sao cần&#x20;**`idempotency_key`**?**

Trong các API thanh toán, tạo đơn hàng hoặc xử lý giao dịch, một request có thể bị gửi nhiều lần.

Ví dụ:

```
POST /api/payments
```

Khách bấm thanh toán, nhưng mạng bị chậm. Frontend gửi lại request.

Nếu không có cơ chế chống trùng, có thể ghi nhận thanh toán hai lần.

Idempotency giúp một yêu cầu nghiệp vụ chỉ được ghi nhận một lần theo khóa định danh tương ứng.

## **5. Vì sao cần transaction?**

Ví dụ khách đặt hàng 2 chiếc iPhone.

Backend phải thực hiện:

1. Tạo đơn hàng.
2. Tạo chi tiết đơn hàng.
3. Giữ hàng.
4. Cập nhật tồn kho đang giữ.
5. Cập nhật trạng thái đơn hàng.
6. Ghi lịch sử trạng thái.

Nếu bước 4 thất bại nhưng bước 1–3 đã lưu thành công thì dữ liệu có thể không đồng nhất.

Do đó, các thao tác liên quan cần được thiết kế trong transaction phù hợp.

Trong Java Spring Boot, bạn thường sử dụng:

```
@Transactional
public void createOrder(CreateOrderRequest request) {
    // Validate customer and products

    // Create sales order

    // Create order items

    // Reserve inventory

    // Update order status

    // Save order history
}
```

Đây là ví dụ minh họa cấu trúc xử lý, không phải code đã triển khai cho database của bạn.

# **PHẦN 11. Những điểm cần kiểm tra hoặc bổ sung**

Database này khá đầy đủ, nhưng có một số điểm bạn cần chú ý khi triển khai thực tế.

| Vấn đề           | Nhận xét và hướng xử lý                                                                                    |
| ---------------- | ---------------------------------------------------------------------------------------------------------- |
| Phân quyền       | Có bảng vai trò nhưng chưa thấy bảng quyền chi tiết và liên kết vai trò-quyền.                             |
| Địa chỉ mặc định | Cần đảm bảo một khách hàng không có nhiều địa chỉ mặc định ngoài ý muốn.                                   |
| Giá sản phẩm     | Cần kiểm soát không có nhiều mức giá APPROVED cùng hiệu lực cho một sản phẩm nếu nghiệp vụ không cho phép. |
| Khuyến mãi       | Cần xử lý trường hợp nhiều chương trình cùng áp dụng cho một sản phẩm.                                     |
| Tồn kho          | Phải kiểm soát đồng thời để tránh bán vượt tồn.                                                            |
| Thanh toán       | Cần kiểm tra tổng tiền thanh toán, giao dịch void và hoàn tiền.                                            |
| Đơn hàng         | Cần quy định rõ các chuyển đổi trạng thái hợp lệ.                                                          |
| Trả hàng         | Cần kiểm tra số lượng trả không vượt số lượng thực tế đã giao trừ số lượng đã trả trước đó.                |
| Hóa đơn          | Cần kiểm tra tính nhất quán giữa tổng tiền dòng, VAT và tổng hóa đơn.                                      |
| Điều chuyển kho  | Cần quy định rõ cách xử lý hàng đang vận chuyển khi phiếu ở trạng thái DISPATCHED.                         |

Một số giới hạn cụ thể của schema:

- `source_type` và `source_id` trong `inventory_movements` là cặp tham chiếu đa hình, chưa có khóa ngoại trực tiếp đảm bảo bản ghi nghiệp vụ nguồn tồn tại.
- Chưa thấy bảng quản lý nhà cung cấp và phiếu nhập hàng mua từ nhà cung cấp. Vì vậy, chức năng mua hàng/nhập hàng từ nhà cung cấp chưa được thể hiện đầy đủ.
- Chưa thấy bảng quản lý giỏ hàng riêng.
- Chưa thấy bảng chi tiết lịch sử thanh toán hoặc kết nối với các cổng thanh toán bên ngoài.
- Các quy tắc chuyển trạng thái đơn hàng, giữ hàng và thanh toán chưa thể xác định đầy đủ chỉ bằng cấu trúc bảng.

Những điểm này không có nghĩa database sai. Chúng có thể được xử lý bằng logic Java, stored procedure, trigger hoặc các thành phần khác chưa xuất hiện trong file bạn gửi.

# **PHẦN 12. Nếu tự xây dựng dự án này bằng Java Spring Boot, cần làm những API nào?**

Đây là phần giúp bạn chuyển từ hiểu database sang biết cách triển khai dự án.

Tôi đề xuất chia API theo module như sau:

| Module             | API tiêu biểu                                                                                                    |
| ------------------ | ---------------------------------------------------------------------------------------------------------------- |
| Authentication     | `POST /api/auth/login`                                                                                           |
| Users              | `GET /api/users`, `POST /api/users`                                                                              |
| Roles              | `GET /api/roles`, `POST /api/roles`                                                                              |
| Customers          | `GET /api/customers`, `POST /api/customers`                                                                      |
| Customer addresses | `GET /api/customers/{id}/addresses`, `POST /api/customers/{id}/addresses`                                        |
| Categories         | `GET /api/categories`, `POST /api/categories`                                                                    |
| Products           | `GET /api/products`, `POST /api/products`, `PUT /api/products/{id}`                                              |
| Product prices     | `GET /api/products/{id}/prices`, `POST /api/products/{id}/prices`                                                |
| Promotions         | `GET /api/promotions`, `POST /api/promotions`                                                                    |
| Locations          | `GET /api/locations`, `POST /api/locations`                                                                      |
| Inventory          | `GET /api/inventory/balances`, `GET /api/inventory/movements`                                                    |
| Orders             | `POST /api/orders`, `GET /api/orders`, `GET /api/orders/{id}`                                                    |
| Order status       | `POST /api/orders/{id}/confirm`, `POST /api/orders/{id}/cancel`                                                  |
| Payments           | `POST /api/payments`, `GET /api/orders/{id}/payments`                                                            |
| Fulfillments       | `POST /api/fulfillments`, `GET /api/orders/{id}/fulfillments`                                                    |
| Stock transfers    | `POST /api/stock-transfers`, `POST /api/stock-transfers/{id}/dispatch`, `POST /api/stock-transfers/{id}/receive` |
| Returns            | `POST /api/returns`, `POST /api/returns/{id}/approve`                                                            |
| Refunds            | `POST /api/refunds`, `POST /api/refunds/{id}/process`                                                            |
| Invoices           | `GET /api/invoices`, `GET /api/invoices/{id}`                                                                    |

Đây là danh sách API đề xuất để bạn hình dung cấu trúc. Không phải tất cả các endpoint này đã tồn tại trong database hoặc được xác nhận là có trong dự án.

## **Thứ tự nên triển khai**

Nếu mới bắt đầu học Backend, không nên viết tất cả module cùng lúc.

## **Lộ trình xây dựng dự án bán hàng**

1. **Giai đoạn 1 – Nền tảng**
   - Authentication
   - Users và Roles
   - Customers
   - Categories
   - Products

   Ưu tiên học đầu tiên
2. **Giai đoạn 2 – Giá và khuyến mãi**
   - Product prices
   - Tax categories
   - Tax rates
   - Promotions
3. **Giai đoạn 3 – Đơn hàng**
   - Tạo đơn hàng
   - Thêm sản phẩm vào đơn
   - Tính tiền
   - Xác nhận đơn
   - Hủy đơn
   - Lịch sử trạng thái
4. **Giai đoạn 4 – Quản lý kho**
   - Locations
   - Inventory balances
   - Inventory reservations
   - Inventory movements
5. **Giai đoạn 5 – Hoàn thiện bán hàng**
   - Payments
   - Fulfillments
   - Invoices
   - Returns
   - Refunds
   - Stock transfers

# **PHẦN 13. Những kiến thức bạn nên nắm vững sau khi đọc database**

Tôi muốn bạn tập trung vào 8 kiến thức sau:

| Kiến thức                  | Bạn cần hiểu                                                        |
| -------------------------- | ------------------------------------------------------------------- |
| Primary Key / Foreign Key  | Các bảng liên kết với nhau như thế nào.                             |
| One-to-Many / Many-to-Many | Vì sao cần bảng trung gian.                                         |
| JOIN                       | Truy vấn dữ liệu từ nhiều bảng.                                     |
| Transaction                | Đảm bảo nhiều thao tác database thành công hoặc thất bại cùng nhau. |
| Index                      | Tối ưu tốc độ truy vấn.                                             |
| Snapshot                   | Lưu dữ liệu lịch sử tại thời điểm giao dịch.                        |
| Idempotency                | Chống xử lý trùng request.                                          |
| State Machine              | Kiểm soát chuyển đổi trạng thái nghiệp vụ.                          |

Đặc biệt, hãy học cách phân biệt:

- Repository: Truy vấn và thao tác database.
- Service: Xử lý logic nghiệp vụ.
- Controller: Tiếp nhận HTTP request và trả response.
- DTO: Định nghĩa dữ liệu đầu vào và đầu ra API.
- Entity: Ánh xạ dữ liệu với bảng database.

Đây là những phần bạn sẽ sử dụng thường xuyên khi xây dựng dự án Spring Boot.

# **PHẦN 14. Bài tập thực hành để kiểm tra bạn đã hiểu database chưa**

Tôi đề xuất bạn thực hành theo thứ tự dưới đây thay vì chỉ đọc lý thuyết.

**Bài kiểm tra kiến thức Database**

0/6 câu

**Câu 1. Một sản phẩm có thể có nhiều mức giá theo thời gian. Dữ liệu giá nên được lưu ở bảng nào?**

products

products_prices

sales_orders

**Câu 2. Khách đặt 5 sản phẩm nhưng hệ thống chưa giao hàng. Bảng nào quản lý số lượng đang giữ?**

inventory_movements

inventory_reservations

fulfillments

**Câu 3. Nếu tên sản phẩm thay đổi sau khi khách đã đặt hàng, hệ thống lấy tên cũ từ đâu?**

products.product_name

sales_order_items.product_name_snapshot

products_prices

**Câu 4. Bảng nào lưu lịch sử tăng giảm số lượng tồn kho?**

inventory_balances

inventory_movements

locations

**Câu 5. Một đơn hàng có thể thanh toán nhiều lần không?**

Có, bảng payments có quan hệ một-nhiều với sales_orders

Không, mỗi đơn chỉ có một payment

Phải tạo một sales_orders mới

**Câu 6. Khách trả 2 sản phẩm nhưng chỉ 1 sản phẩm đủ điều kiện nhập lại kho. Cột nào lưu số lượng được nhập lại?**

quantity

return_value_vnd

restock_quantity

Nộp bài

# **Kết luận**

Tôi đếm được **30 bảng trong file SQL bạn gửi** (không phải 34 bảng như phần tổng quan ban đầu đã ghi). Đây là một thiết kế database bán hàng tương đối nâng cao, có nhiều nghiệp vụ hơn một website CRUD bán hàng thông thường.&#x20;

Văn bản đã dán (1).txt



Nếu mục tiêu của bạn là học cách xây dựng dự án tương tự bằng Java Spring Boot, tôi khuyên nên tập trung sâu vào 3 luồng:

1. **Product → Price → Promotion:** Hiểu cách quản lý sản phẩm và giá bán.
2. **Order → Inventory → Fulfillment:** Hiểu cách tạo đơn, giữ hàng, xuất kho và giao hàng.
3. **Payment → Invoice → Return → Refund:** Hiểu cách xử lý tiền và các giao dịch sau bán hàng.

**Bước tiếp theo tôi đề xuất:** Hãy bắt đầu bằng việc phân tích sâu luồng `POST /api/orders` — từ lúc Frontend gửi JSON request, Backend nhận dữ liệu, kiểm tra sản phẩm, tính tiền, truy vấn PostgreSQL, tạo đơn hàng, tạo order items, giữ tồn kho và trả JSON response. Đây là nghiệp vụ trung tâm mà một Backend Developer cần thực sự hiểu và tự triển khai được.