# **PHÂN TÍCH TOÀN BỘ DATABASE FUNCTIONS – HỆ THỐNG BÁN HÀNG**

Tôi đã đọc file SQL functions bạn gửi. Đây là phần xử lý nghiệp vụ Backend nằm trực tiếp trong PostgreSQL, được viết bằng **PL/pgSQL**.

Điểm quan trọng: File này không chỉ chứa các câu lệnh truy vấn SQL thông thường. Nó chứa các hàm thực hiện nghiệp vụ như:

- Kiểm tra quyền người dùng.
- Tạo đơn hàng và tính tiền.
- Đề xuất, phê duyệt giá sản phẩm.
- Xác nhận đơn và tự động giữ hàng.
- Thanh toán và chống thanh toán trùng.
- Xuất kho, giao hàng.
- Xuất hóa đơn và tính VAT.
- Trả hàng, hoàn tiền.
- Điều chỉnh và điều chuyển tồn kho.
- Thống kê doanh thu.

Tôi sẽ phân tích theo góc nhìn của một Backend Developer Java Spring Boot: **Function làm gì, nhận tham số nào, đọc bảng nào, ghi bảng nào, xử lý nghiệp vụ ra sao, được gọi ở thời điểm nào và liên quan đến API nào.**

# **PHẦN 1. Hiểu kiến trúc xử lý của hệ thống**

## **1. Function trong database là gì?**

Thông thường khi làm Java Spring Boot, bạn có thể xử lý nghiệp vụ như sau:

**Frontend**

Gửi HTTP Request

**Controller**

Nhận và kiểm tra request

**Service**

Xử lý logic nghiệp vụ

**Repository**

Truy vấn SQL / gọi Stored Function

**PostgreSQL**

Lưu trữ dữ liệu

Trong dự án bạn gửi, một phần lớn logic nghiệp vụ được đưa xuống PostgreSQL.

Ví dụ:

Thay vì Java tự thực hiện:

1. Kiểm tra sản phẩm.
2. Lấy giá bán.
3. Tính khuyến mãi.
4. Tính VAT.
5. Tạo đơn hàng.
6. Tạo chi tiết đơn hàng.

Java chỉ cần gọi một function:

```
SELECT *
FROM sales.sales_open_order(
    'ONLINE',
    10,
    5,
    '[{"product_id":1,"quantity":2}]'::jsonb,
    NULL,
    NULL
);
```

Function `sales_open_order` sẽ tự xử lý các bước nghiệp vụ trên.

**Đây là mô hình Database-centric: một phần đáng kể logic nghiệp vụ được triển khai trong database thay vì hoàn toàn nằm trong Java Service.**

## **2. Phân biệt FUNCTION và PROCEDURE**

Trong file có cả hai loại.

| Tiêu chí | FUNCTION             | PROCEDURE                     |
| -------- | -------------------- | ----------------------------- |
| Tạo bằng | `CREATE FUNCTION`    | `CREATE PROCEDURE`            |
| Gọi bằng | `SELECT`             | `CALL`                        |
| Trả về   | Có thể trả dữ liệu   | Có thể dùng OUT/INOUT         |
| Mục đích | Xử lý và trả kết quả | Điều phối một quy trình xử lý |
| Ví dụ    | `sales_open_order`   | `sales_process_command`       |

Một điểm quan trọng: Procedure trong file này đóng vai trò điều phối các function khác.

## **3. Kiến trúc đặc biệt của dự án**

## **Cơ chế xử lý command**

**Java Backend**

**sales_process_command**

Nhận p_cmd và p_json_input

**CASE p_cmd**

- `sales_order__open`
- `sales_order__confirm`
- `payment__record`
- `fulfillment__dispatch`
- `invoice__issue`
- `sales_return__request`

**Các FUNCTION nghiệp vụ**

Thực hiện kiểm tra, tính toán và cập nhật dữ liệu

**Các bảng sales**

INSERT / UPDATE / SELECT

Ví dụ Java gửi:

```
{
  "cmd": "sales_order__open",
  "json_input": {
    "channel": "ONLINE",
    "customer_id": 10,
    "items": [
      {
        "product_id": 1,
        "quantity": 2
      }
    ]
  },
  "actor_id": 10
}
```

Procedure nhận command `sales_order__open`, sau đó gọi `sales_open_order()`.

Như vậy, bạn chỉ cần hiểu hai lớp:

- `sales_process_command`: Điều phối.
- Các function bên trong: Xử lý nghiệp vụ thực tế.

# **PHẦN 2. Danh sách toàn bộ functions trong file**

Tôi chia các function thành 8 nhóm nghiệp vụ để bạn dễ học.

| Nhóm         | Function / Procedure             | Chức năng                      |
| ------------ | -------------------------------- | ------------------------------ |
| Phân quyền   | `auth_require_role`              | Kiểm tra quyền                 |
| Thanh toán   | `payments_refresh_status`        | Tính lại trạng thái thanh toán |
| Đơn hàng     | `sales_open_order`               | Tạo đơn hàng                   |
| Giá sản phẩm | `products_propose_price`         | Đề xuất giá                    |
| Giá sản phẩm | `products_approve_price`         | Phê duyệt giá                  |
| Đơn hàng     | `sales_confirm_order`            | Xác nhận đơn, giữ hàng         |
| Đơn hàng     | `sales_cancel_order`             | Hủy đơn                        |
| Thanh toán   | `payments_record`                | Ghi nhận thanh toán            |
| Đơn hàng     | `inventory_expire_online_orders` | Hết hạn đơn online             |
| Giao hàng    | `fulfillments_dispatch`          | Xuất hàng                      |
| Giao hàng    | `fulfillments_mark_delivered`    | Xác nhận giao hàng             |
| Hóa đơn      | `invoices_issue`                 | Phát hành hóa đơn              |
| Báo cáo      | `reports_weekly_sales`           | Báo cáo doanh thu tuần         |
| Hoàn tiền    | `refunds_request_overpayment`    | Yêu cầu hoàn tiền thừa         |
| Hoàn tiền    | `refunds_process_method`         | Chọn phương thức hoàn tiền     |
| Hoàn tiền    | `refunds_complete`               | Hoàn tất hoàn tiền             |
| Trả hàng     | `returns_request`                | Tạo yêu cầu trả hàng           |
| Trả hàng     | `returns_approve`                | Duyệt trả hàng                 |
| Trả hàng     | `returns_inspect`                | Kiểm tra hàng trả              |
| Trả hàng     | `returns_complete`               | Hoàn tất trả hàng              |
| Kho          | `inventory_adjust`               | Điều chỉnh tồn kho             |
| Kho          | `stock_transfers_dispatch`       | Xuất kho điều chuyển           |
| Kho          | `stock_transfers_receive`        | Nhận hàng điều chuyển          |
| Điều phối    | `sales_process_command`          | Tiếp nhận và điều phối command |

Có tổng cộng **23 FUNCTION và 1 PROCEDURE** trong file này.

# **PHẦN 3. Phân tích chi tiết từng nhóm FUNCTION**

## **Nhóm 1. Phân quyền người dùng**

### **1.1.&#x20;**`auth_require_role()`

Function nền tảng

Chức năng: Kiểm tra người dùng có đủ quyền để thực hiện một nghiệp vụ hay không.

Khai báo:

```
CREATE FUNCTION auth_require_role(
    p_user_id BIGINT,
    p_allowed_roles TEXT[]
)
RETURNS VOID
```

**Tham số đầu vào:**

| Tham số           | Ý nghĩa                                |
| ----------------- | -------------------------------------- |
| `p_user_id`       | ID người dùng đang thực hiện hành động |
| `p_allowed_roles` | Danh sách role được phép               |

Ví dụ:

```
SELECT sales.auth_require_role(
    5,
    ARRAY['ADMIN', 'MANAGER']
);
```

Có nghĩa là kiểm tra user ID 5 có role ADMIN hoặc MANAGER hay không.

**Function thực hiện gì?**

Nó JOIN ba bảng:

- `auth_users`: Thông tin người dùng.
- `auth_user_roles`: Liên kết người dùng với vai trò.
- `auth_roles`: Danh sách vai trò.

Điều kiện kiểm tra:

```
WHERE u.user_id = p_user_id
  AND u.is_active
  AND r.role_code = ANY (p_allowed_roles)
```

Giải thích:

- User phải tồn tại.
- User phải đang hoạt động.
- User phải có ít nhất một role nằm trong danh sách cho phép.

Nếu không thỏa mãn:

```
RAISE EXCEPTION USING
    ERRCODE = 'P1007',
    MESSAGE = 'User is not authorized for this operation';
```

Nghĩa là báo lỗi không có quyền truy cập.

**Ví dụ nghiệp vụ:**

Nhân viên bán hàng muốn phê duyệt giá sản phẩm.

Hệ thống chỉ cho phép:

- ADMIN
- MANAGER

Nếu SALES gọi function phê duyệt giá, hệ thống sẽ từ chối.

**Các function sử dụng nó:** Gần như tất cả nghiệp vụ quan trọng như xác nhận đơn, thanh toán, xuất hàng, hoàn tiền, điều chỉnh kho.

Đây là function nền tảng, nên đọc đầu tiên.&#x20;

Văn bản đã dán (1)(1).txt



## **Nhóm 2. Quản lý giá sản phẩm**

Nhóm này có hai function phối hợp với nhau.

## **Quy trình thay đổi giá bán**

**Nhân viên đề xuất giá mới**

`products_propose_price()`

**products_prices**

PENDING

**Quản lý phê duyệt**

`products_approve_price()`

**Giá được sử dụng khi tạo đơn**

APPROVED

### **2.1.&#x20;**`products_propose_price()`

Chức năng: Đề xuất một mức giá mới cho sản phẩm.

```
products_propose_price(
    p_product_id BIGINT,
    p_unit_price_vnd BIGINT,
    p_valid_from TIMESTAMPTZ,
    p_proposed_by BIGINT
)
RETURNS BIGINT
```

| Tham số            | Ý nghĩa                   | Ví dụ      |
| ------------------ | ------------------------- | ---------- |
| `p_product_id`     | ID sản phẩm               | 1          |
| `p_unit_price_vnd` | Giá đề xuất               | 20000000   |
| `p_valid_from`     | Thời điểm bắt đầu áp dụng | 2026-11-20 |
| `p_proposed_by`    | Người đề xuất             | 5          |

Các bước xử lý:

1. Kiểm tra quyền ADMIN, MANAGER hoặc SALES.
2. Kiểm tra giá không được âm.
3. Kiểm tra thời gian áp dụng không được NULL.
4. Kiểm tra sản phẩm tồn tại và đang hoạt động.
5. INSERT vào `products_prices`.
6. Trả về `product_price_id`.

Ví dụ dữ liệu sau khi chạy:

| product_price_id | product_id | unit_price_vnd | approval_status |
| ---------------- | ---------- | -------------- | --------------- |
| 15               | 1          | 20.000.000     | PENDING         |

Lưu ý: Function này chưa làm cho giá mới được sử dụng ngay. Nó chỉ tạo đề xuất.

### **2.2.&#x20;**`products_approve_price()`

Chức năng: Phê duyệt mức giá đã đề xuất.

```
products_approve_price(
    p_product_price_id BIGINT,
    p_approved_by BIGINT
)
```

Các bước:

1. Kiểm tra người duyệt có quyền ADMIN hoặc MANAGER.
2. Truy vấn mức giá theo ID.
3. Khóa bản ghi bằng `FOR UPDATE`.
4. Kiểm tra giá đang ở trạng thái `PENDING`.
5. Đóng thời gian hiệu lực của mức giá cũ.
6. Kiểm tra có bị trùng khoảng thời gian hiệu lực không.
7. Cập nhật trạng thái thành `APPROVED`.
8. Lưu người duyệt và thời gian duyệt.

Điểm quan trọng:

```
SELECT *
FROM sales.products_prices
WHERE product_price_id = p_product_price_id
FOR UPDATE;
```

`FOR UPDATE` khóa dòng đang xử lý để tránh hai người cùng thao tác phê duyệt trên một bản ghi.

**Ví dụ:**

Giá cũ:

| Giá      | valid_from | valid_to | Status   |
| -------- | ---------- | -------- | -------- |
| 18 triệu | 01/11      | NULL     | APPROVED |

Đề xuất giá mới:

| Giá      | valid_from | valid_to | Status  |
| -------- | ---------- | -------- | ------- |
| 20 triệu | 20/11      | NULL     | PENDING |

Sau khi duyệt:

| Giá      | valid_from | valid_to | Status   |
| -------- | ---------- | -------- | -------- |
| 18 triệu | 01/11      | 20/11    | APPROVED |
| 20 triệu | 20/11      | NULL     | APPROVED |

Như vậy hệ thống có thể lưu lịch sử giá mà không làm mất dữ liệu giá cũ.

## **Nhóm 3. Quản lý đơn hàng**

Đây là nhóm quan trọng nhất của hệ thống.

### **3.1.&#x20;**`sales_open_order()`

Nghiệp vụ trung tâm

Chức năng: Tạo một đơn hàng mới và tính toán tổng tiền dự kiến.

Khai báo:

```
sales_open_order(
    p_channel TEXT,
    p_customer_id BIGINT,
    p_created_by BIGINT,
    p_items JSONB,
    p_shipping_address JSONB,
    p_customer_note TEXT
)
```

**Giải thích tham số:**

| Tham số              | Ý nghĩa            | Ví dụ               |
| -------------------- | ------------------ | ------------------- |
| `p_channel`          | Kênh bán           | ONLINE / STORE      |
| `p_customer_id`      | ID khách hàng      | 10                  |
| `p_created_by`       | Người tạo đơn      | 10                  |
| `p_items`            | Danh sách sản phẩm | JSON array          |
| `p_shipping_address` | Địa chỉ giao hàng  | JSON object         |
| `p_customer_note`    | Ghi chú khách hàng | Giao giờ hành chính |

Ví dụ đầu vào:

```
{
  "channel": "ONLINE",
  "customer_id": 10,
  "items": [
    {
      "product_id": 1,
      "quantity": 2
    },
    {
      "product_id": 2,
      "quantity": 1
    }
  ],
  "shipping_address": {
    "recipient_name": "Nguyen Van A",
    "phone": "0900000000",
    "address": "Ha Noi"
  },
  "customer_note": "Giao giờ hành chính"
}
```

**Phân tích từng bước bên trong function**

## **Luồng xử lý sales_open_order**

1. **Kiểm tra dữ liệu đầu vào**

   Kiểm tra channel, items, customer, địa chỉ giao hàng và người tạo đơn.
2. **Kiểm tra quyền**
   - ONLINE: người tạo phải có role CUSTOMER và sở hữu tài khoản khách hàng.
   - STORE: người tạo phải có ADMIN, MANAGER hoặc SALES.
3. **Tạo mã đơn hàng**

   Ví dụ `SO-20261119-0000000001`.
4. **INSERT sales_orders**

   Lưu thông tin chung của đơn hàng, địa chỉ snapshot, người tạo.
5. **Duyệt từng sản phẩm**

   Dùng `jsonb_to_recordset` để chuyển JSON thành các dòng dữ liệu SQL.
6. **Kiểm tra sản phẩm**

   Đọc bảng `products`, chỉ chấp nhận sản phẩm đang hoạt động.
7. **Lấy giá bán**

   Đọc `products_prices`, chỉ lấy giá APPROVED và đang trong thời gian hiệu lực.
8. **Lấy VAT**

   Đọc `products_tax_rates` dựa trên nhóm thuế của sản phẩm.
9. **Áp dụng khuyến mãi**

   Đọc `promotions` và `promotions_products`, chọn chương trình có mức giảm cao nhất trong các chương trình hợp lệ.
10. **Tạo chi tiết đơn hàng**

    INSERT `sales_order_items`, lưu SKU, tên sản phẩm, giá, khuyến mãi và VAT snapshot.
11. **Tính tổng tiền**

    Tính tiền hàng, VAT và tổng tiền dự kiến.
12. **Lưu lịch sử trạng thái**

    Ghi `DRAFT` vào `sales_order_status_history`.

### **Cách function tính tiền**

Giả sử:

- Giá bán: 20.000.000 đồng.
- Số lượng: 2.
- Giảm giá mỗi sản phẩm: 500.000 đồng.
- VAT: 10%.

Công thức:

\\[ \text{Tiền hàng} = 20.000.000 \times 2 \\]

\\[ \text{Giảm giá} = 500.000 \times 2 \\]

\\[ \text{Net} = 40.000.000 - 1.000.000 =39.000.000 \\]

\\[ \text{VAT}=39.000.000\times10\\%=3.900.000 \\]

\\[ \text{Total}=42.900.000 \\]

Dữ liệu được ghi vào:

| Bảng                         | Dữ liệu                         |
| ---------------------------- | ------------------------------- |
| `sales_orders`               | Thông tin đơn hàng và tổng tiền |
| `sales_order_items`          | Chi tiết từng sản phẩm          |
| `sales_order_status_history` | Lịch sử tạo đơn                 |

**Điều cần nhớ:** `sales_open_order()` chưa giữ hàng và chưa ghi nhận thanh toán. Nó chỉ tạo đơn ở trạng thái DRAFT.

Một chi tiết kỹ thuật đáng học là function cộng các dòng có cùng `product_id` trước khi xử lý. Điều này tránh một sản phẩm xuất hiện hai lần trong request làm phát sinh hai dòng xử lý riêng biệt không cần thiết.

### **3.2.&#x20;**`sales_confirm_order()`

Chức năng: Xác nhận đơn hàng và tự động phân bổ tồn kho.

Đây là một function rất đáng học vì nó xử lý nghiệp vụ kho và đồng thời giải quyết vấn đề nhiều đơn cùng tranh chấp tồn kho.

Đầu vào:

```
sales_confirm_order(
    p_order_id BIGINT,
    p_actor BIGINT
)
```

Các bước:

1. Truy vấn đơn hàng.
2. Khóa đơn hàng bằng `FOR UPDATE`.
3. Chỉ cho phép xác nhận đơn DRAFT.
4. Kiểm tra quyền người thực hiện.
5. Duyệt từng sản phẩm trong `sales_order_items`.
6. Tìm các địa điểm có thể giữ hàng.
7. Sắp xếp theo `allocation_priority`.
8. Đọc tồn kho từng địa điểm.
9. Tính số lượng còn khả dụng.
10. Tạo reservation.
11. Tăng `reserved_qty`.
12. Cập nhật đơn thành CONFIRMED.
13. Ghi lịch sử trạng thái.

Công thức:

\\[ Available = OnHand - Reserved \\]

Ví dụ:

| Kho   | On hand | Reserved | Available |
| ----- | ------- | -------- | --------- |
| Kho A | 100     | 20       | 80        |
| Kho B | 50      | 10       | 40        |

Khách đặt 90 sản phẩm.

Function sẽ:

- Giữ 80 sản phẩm ở kho A.
- Giữ 10 sản phẩm ở kho B.

Tạo hai bản ghi trong `inventory_reservations`.

Sau đó:

| Kho   | On hand | Reserved |
| ----- | ------- | -------- |
| Kho A | 100     | 100      |
| Kho B | 50      | 20       |

Hệ thống không giảm `on_hand_qty` tại thời điểm giữ hàng. Chỉ tăng số lượng đang giữ.

**Điểm đặc biệt:**

Đơn ONLINE có thời gian giữ hàng 15 phút.

```
CURRENT_TIMESTAMP + INTERVAL '15 minutes'
```

Nếu khách không thanh toán trong thời gian này, hệ thống có thể giải phóng hàng bằng function hết hạn đơn.

### **3.3.&#x20;**`sales_cancel_order()`

Chức năng: Hủy đơn hàng và giải phóng số hàng đã giữ.

Đầu vào:

```
sales_cancel_order(
    p_order_id BIGINT,
    p_actor BIGINT,
    p_reason TEXT
)
```

Các bước:

1. Lấy đơn hàng và khóa bản ghi.
2. Chỉ cho phép hủy DRAFT hoặc CONFIRMED.
3. Kiểm tra quyền.
4. Không cho hủy toàn bộ đơn nếu hàng đã được xuất.
5. Tìm các reservation đang ACTIVE hoặc PARTIAL.
6. Tính số hàng chưa xuất và chưa giải phóng.
7. Giảm `reserved_qty`.
8. Cập nhật reservation thành RELEASED.
9. Cập nhật đơn hàng thành CANCELLED.
10. Ghi lịch sử trạng thái.
11. Nếu đã nhận tiền thì tạo yêu cầu hoàn tiền.
12. Tính lại trạng thái thanh toán.

Ví dụ:

Trước khi hủy:

- On hand: 100.
- Reserved: 20.
- Available: 80.

Sau khi hủy:

- On hand: 100.
- Reserved: 0.
- Available: 100.

Lưu ý: Hủy đơn không làm hàng nhập thêm vào kho, vì hàng đó chưa được xuất. Chỉ giải phóng số lượng đang giữ.

Ba function `sales_open_order`, `sales_confirm_order`, `sales_cancel_order` tạo thành vòng đời đầu tiên của một đơn hàng.&#x20;

Văn bản đã dán (1)(1).txt



## **Nhóm 4. Quản lý thanh toán**

Nhóm này có hai function chính.

### **4.1.&#x20;**`payments_record()`

Nghiệp vụ quan trọng

Chức năng: Ghi nhận khách hàng đã thanh toán một khoản tiền cho đơn hàng.

Khai báo:

```
payments_record(
    p_order_id BIGINT,
    p_method TEXT,
    p_amount_vnd BIGINT,
    p_idempotency_key TEXT,
    p_external_reference TEXT,
    p_received_by BIGINT
)
```

| Tham số                | Ý nghĩa                             |
| ---------------------- | ----------------------------------- |
| `p_order_id`           | Đơn hàng cần thanh toán             |
| `p_method`             | CASH hoặc BANK_TRANSFER             |
| `p_amount_vnd`         | Số tiền thanh toán                  |
| `p_idempotency_key`    | Khóa chống ghi nhận trùng           |
| `p_external_reference` | Mã giao dịch bên ngoài              |
| `p_received_by`        | Người thực hiện/ghi nhận thanh toán |

**Luồng xử lý:**

1. Tìm đơn hàng và khóa đơn hàng.
2. Kiểm tra quyền người thanh toán.
3. Kiểm tra đơn hàng không bị CANCELLED hoặc EXPIRED.
4. Kiểm tra đơn đã CONFIRMED.
5. Kiểm tra thời gian thanh toán chưa hết hạn nếu là ONLINE.
6. Kiểm tra phương thức thanh toán.
7. Kiểm tra số tiền phải lớn hơn 0.
8. Kiểm tra idempotency key.
9. Nếu key đã tồn tại, kiểm tra dữ liệu có giống giao dịch trước không.
10. Nếu chưa tồn tại, INSERT vào `payments`.
11. Gọi `payments_refresh_status()` để cập nhật trạng thái thanh toán.
12. Nếu đơn online đã thanh toán đủ, bỏ thời hạn hết hạn đơn.

### **Idempotency hoạt động như thế nào?**

Đây là phần bạn nên hiểu thật kỹ.

Giả sử khách gửi request thanh toán:

```
{
  "order_id": 100,
  "method": "BANK_TRANSFER",
  "amount_vnd": 42900000,
  "idempotency_key": "PAY-ORDER-100-001",
  "external_reference": "BANK123"
}
```

Request được gửi thành công nhưng phía Frontend không nhận được response do mạng bị lỗi.

Frontend gửi lại đúng request.

Nếu không có idempotency, hệ thống có thể ghi nhận hai khoản thanh toán.

Nhưng function kiểm tra:

```
SELECT *
FROM sales.payments
WHERE order_id = p_order_id
  AND idempotency_key = p_idempotency_key;
```

Nếu đã tồn tại:

- Cùng số tiền và phương thức: Trả lại ID thanh toán cũ.
- Khác số tiền hoặc phương thức: Báo lỗi.

Nhờ đó, một request được gửi lặp lại không tạo ra giao dịch thanh toán mới.

### **4.2.&#x20;**`payments_refresh_status()`

Chức năng: Tính lại trạng thái thanh toán của đơn hàng dựa trên toàn bộ giao dịch.

Đây không phải function trực tiếp nhận tiền. Nó chỉ tính toán và cập nhật trạng thái.

Đọc các bảng:

- `sales_orders`
- `payments`
- `refunds`
- `returns`
- `fulfillments`
- `invoices`

Các biến quan trọng:

| Biến               | Ý nghĩa                              |
| ------------------ | ------------------------------------ |
| `v_paid`           | Tổng tiền đã nhận                    |
| `v_refunded`       | Tổng tiền đã hoàn                    |
| `v_pending_refund` | Tổng tiền đang chờ hoàn              |
| `v_returned`       | Tổng giá trị hàng đã trả             |
| `v_target`         | Số tiền khách thực tế cần thanh toán |

Công thức cơ bản:

\\[ \text{Thực thu} = \text{Đã thanh toán} - \text{Đã hoàn tiền} \\]

Ví dụ:

- Khách cần trả: 42,9 triệu.
- Đã thanh toán: 40 triệu.
- Đã hoàn tiền: 0.

Trạng thái: `PARTIALLY_PAID`.

Nếu đã thanh toán 42,9 triệu:

Trạng thái: `PAID`.

Nếu đã thanh toán 45 triệu:

Trạng thái: `OVERPAID`.

Nếu đã thanh toán 42,9 triệu nhưng đang chờ hoàn 2 triệu:

Trạng thái: `REFUND_PENDING`.

Các trạng thái function có thể tạo ra:

| Trạng thái           | Ý nghĩa                         |
| -------------------- | ------------------------------- |
| `UNPAID`             | Chưa thanh toán                 |
| `PARTIALLY_PAID`     | Thanh toán một phần             |
| `PAID`               | Thanh toán đủ                   |
| `OVERPAID`           | Thanh toán thừa                 |
| `REFUND_PENDING`     | Đang chờ hoàn tiền              |
| `PARTIALLY_REFUNDED` | Đã hoàn một phần                |
| `REFUNDED`           | Đã hoàn toàn bộ số tiền đã nhận |

Điểm đặc biệt: Nếu đơn đã hoàn tất giao hàng và tất cả các lần giao đã có hóa đơn, function dùng `invoiced_total_vnd` làm số tiền cần thanh toán thay vì tiếp tục dùng `estimated_total_vnd`.

Điều này giúp tính toán chính xác hơn khi giá trị thực tế trên hóa đơn khác giá trị ước tính ban đầu.

## **Nhóm 5. Quản lý thời hạn đơn hàng ONLINE**

### **5.1.&#x20;**`inventory_expire_online_orders()`

Chức năng: Tự động hết hạn các đơn ONLINE đã xác nhận nhưng khách chưa thanh toán đủ trong thời gian quy định.

Khai báo:

```
inventory_expire_online_orders(
    p_batch_size INTEGER DEFAULT 100
)
RETURNS INTEGER
```

Tham số:

- `p_batch_size`: Số đơn tối đa xử lý trong một lần chạy.
- Mặc định 100.
- Cho phép từ 1 đến 1000.

**Điều kiện tìm đơn hết hạn:**

```
WHERE o.channel = 'ONLINE'
  AND o.order_status = 'CONFIRMED'
  AND o.expires_at <= CURRENT_TIMESTAMP
```

Ngoài ra, đơn chưa được tạo fulfillment.

Luồng xử lý:

1. Tìm danh sách đơn ONLINE hết hạn.
2. Khóa từng đơn bằng `FOR UPDATE SKIP LOCKED`.
3. Kiểm tra tổng tiền đã thanh toán.
4. Nếu đã thanh toán đủ thì không hết hạn.
5. Nếu chưa đủ thì giải phóng reservation.
6. Cập nhật đơn thành EXPIRED.
7. Nếu đã nhận một phần tiền thì tạo yêu cầu hoàn tiền.
8. Ghi lịch sử trạng thái.
9. Tính lại payment status.
10. Trả về số đơn đã hết hạn.

### `SKIP LOCKED`**&#x20;là gì?**

Đây là một kỹ thuật quan trọng trong PostgreSQL.

Giả sử có hai tiến trình cùng chạy function hết hạn đơn hàng:

- Worker A đang xử lý đơn 100.
- Worker B cũng tìm thấy đơn 100.

Nếu không có cơ chế khóa phù hợp, hai worker có thể cùng xử lý một đơn.

`SKIP LOCKED` giúp worker B bỏ qua bản ghi đang bị worker A khóa và chuyển sang bản ghi khác.

Đây là kỹ thuật thường được sử dụng khi triển khai các job xử lý theo batch.

**Trong Java Spring Boot:** Bạn có thể dùng `@Scheduled` để định kỳ gọi function này, ví dụ mỗi phút một lần. Đây là cách tích hợp đề xuất, không có nghĩa file SQL tự động chạy theo lịch.

## **Nhóm 6. Quản lý giao hàng và xuất kho**

Đây là nhóm rất quan trọng vì liên kết đơn hàng với tồn kho thực tế.

### **6.1.&#x20;**`fulfillments_dispatch()`

Nghiệp vụ xuất kho

Chức năng: Tạo phiếu giao hàng hoặc bàn giao hàng cho khách, đồng thời trừ tồn kho.

Khai báo:

```
fulfillments_dispatch(
    p_order_id BIGINT,
    p_location_id BIGINT,
    p_fulfillment_type TEXT,
    p_items JSONB,
    p_actor BIGINT,
    p_tracking_number TEXT
)
```

| Tham số              | Ý nghĩa                             |
| -------------------- | ----------------------------------- |
| `p_order_id`         | Đơn hàng                            |
| `p_location_id`      | Kho xuất hàng                       |
| `p_fulfillment_type` | DELIVERY hoặc STORE_HANDOVER        |
| `p_items`            | Danh sách sản phẩm và số lượng xuất |
| `p_actor`            | Nhân viên thực hiện                 |
| `p_tracking_number`  | Mã vận đơn                          |

Ví dụ:

```
{
  "order_id": 100,
  "location_id": 2,
  "fulfillment_type": "DELIVERY",
  "items": [
    {
      "order_item_id": 501,
      "quantity": 2
    }
  ],
  "tracking_number": "GHN123456"
}
```

**Luồng xử lý:**

1. Kiểm tra quyền nhân viên.
2. Kiểm tra loại giao hàng.
3. Kiểm tra đơn hàng đang CONFIRMED hoặc PARTIALLY_FULFILLED.
4. Nếu đơn ONLINE, phải thanh toán đủ trước khi xuất.
5. Kiểm tra kho hoạt động và có thể giữ hàng.
6. Kiểm tra danh sách sản phẩm.
7. Kiểm tra sản phẩm thuộc đơn hàng.
8. Kiểm tra số lượng xuất không vượt số lượng đang được giữ ở kho.
9. Kiểm tra số lượng chưa được giao trước đó.
10. Kiểm tra số dư tồn kho.
11. Tạo bản ghi `fulfillments`.
12. Tạo các dòng `fulfillments_items`.
13. Cập nhật reservation.
14. Trừ `on_hand_qty`.
15. Trừ `reserved_qty`.
16. Ghi lịch sử biến động vào `inventory_movements`.
17. Tính lại trạng thái đơn hàng.

### **Hai loại fulfillment**

| Loại             | Ý nghĩa                         | Trạng thái ban đầu |
| ---------------- | ------------------------------- | ------------------ |
| `DELIVERY`       | Giao hàng cho khách             | DISPATCHED         |
| `STORE_HANDOVER` | Bàn giao trực tiếp tại cửa hàng | DELIVERED          |

Tại sao `STORE_HANDOVER` được chuyển thẳng sang DELIVERED?

Vì nhân viên bàn giao trực tiếp sản phẩm cho khách tại cửa hàng, không cần qua giai đoạn vận chuyển.

### **Ví dụ tồn kho**

Trước khi xuất:

| Thuộc tính   | Giá trị |
| ------------ | ------- |
| on_hand_qty  | 100     |
| reserved_qty | 20      |
| available    | 80      |

Xuất 2 sản phẩm:

| Thuộc tính   | Giá trị |
| ------------ | ------- |
| on_hand_qty  | 98      |
| reserved_qty | 18      |
| available    | 80      |

Đồng thời thêm một dòng vào `inventory_movements`:

| quantity_delta | movement_type |
| -------------- | ------------- |
| -2             | FULFILLMENT   |

Đây là điểm rất quan trọng: Function không chỉ trừ số lượng tồn kho mà còn ghi lịch sử để có thể kiểm tra nguồn gốc của biến động.

### **6.2.&#x20;**`fulfillments_mark_delivered()`

Chức năng: Xác nhận đơn vị vận chuyển đã giao hàng thành công.

Đầu vào:

```
fulfillments_mark_delivered(
    p_fulfillment_id BIGINT,
    p_actor BIGINT
)
```

Các bước:

1. Kiểm tra quyền.
2. Tìm fulfillment.
3. Chỉ cho phép fulfillment đang DISPATCHED.
4. Cập nhật thành DELIVERED.
5. Lưu thời gian giao hàng.
6. Tính tổng số lượng sản phẩm trong đơn.
7. Tính tổng số lượng đã giao.
8. Nếu đã giao đủ thì cập nhật đơn thành FULFILLED.
9. Nếu chưa giao đủ thì cập nhật thành PARTIALLY_FULFILLED.
10. Ghi lịch sử trạng thái nếu có thay đổi.

Ví dụ:

Đơn hàng có 5 sản phẩm.

Lần giao đầu: 3 sản phẩm.

Trạng thái đơn: `PARTIALLY_FULFILLED`.

Lần giao thứ hai: 2 sản phẩm.

Trạng thái đơn: `FULFILLED`.

Điều này cho thấy hệ thống hỗ trợ giao hàng nhiều lần cho một đơn hàng.

## **Nhóm 7. Quản lý hóa đơn**

### **7.1.&#x20;**`invoices_issue()`

Nghiệp vụ tài chính

Chức năng: Phát hành hóa đơn cho một lần giao hàng đã hoàn tất.

Khai báo:

```
invoices_issue(
    p_fulfillment_id BIGINT,
    p_issued_by BIGINT
)
RETURNS BIGINT
```

**Điều kiện:**

- Người phát hành phải có ADMIN, MANAGER hoặc SALES.
- Fulfillment phải ở trạng thái DELIVERED.
- Fulfillment chưa có hóa đơn.
- Phải có ít nhất một dòng sản phẩm giao hàng.

**Các bước xử lý:**

1. Kiểm tra quyền.
2. Truy vấn fulfillment và khóa bản ghi.
3. Kiểm tra trạng thái DELIVERED.
4. Kiểm tra chưa có hóa đơn.
5. Sinh mã hóa đơn.
6. INSERT `invoices`.
7. Lấy các dòng sản phẩm từ `fulfillments_items`.
8. JOIN `sales_order_items` để lấy giá, tên và thuế snapshot.
9. INSERT `invoices_items`.
10. Tính VAT.
11. INSERT `invoices_tax_summaries`.
12. Cập nhật tổng tiền hóa đơn.
13. Cập nhật `invoiced_total_vnd` trong đơn hàng.
14. Gọi `payments_refresh_status()`.

### **Tại sao phải có&#x20;**`invoices_tax_summaries`**?**

Ví dụ một hóa đơn gồm:

| Sản phẩm | Giá trước VAT | VAT |
| -------- | ------------- | --- |
| A        | 10 triệu      | 10% |
| B        | 5 triệu       | 8%  |
| C        | 3 triệu       | 10% |

Hệ thống cần tổng hợp theo thuế suất:

| VAT | Net      | VAT amount |
| --- | -------- | ---------- |
| 10% | 13 triệu | 1,3 triệu  |
| 8%  | 5 triệu  | 400.000    |

Tổng hóa đơn:

\\[ Net = 18.000.000 \\]

\\[ VAT = 1.700.000 \\]

\\[ Total = 19.700.000 \\]

### **Một kỹ thuật nâng cao trong function này**

Function có đoạn:

```
row_number() OVER (
    PARTITION BY vat_rate_snapshot
    ORDER BY exact_vat - base_vat DESC,
             invoice_item_id
)
```

Đây là cách phân bổ phần lẻ khi tính VAT.

Ví dụ VAT tính ra cho từng dòng là:

- 100,4 đồng.
- 100,4 đồng.
- 100,2 đồng.

Nếu làm tròn từng dòng riêng biệt, tổng VAT có thể không bằng VAT tính trên tổng nhóm.

Function tính VAT tổng theo nhóm thuế trước, sau đó phân bổ phần chênh lệch 1 đồng cho các dòng có phần thập phân lớn nhất.

Đây là kỹ thuật giúp tổng VAT của hóa đơn nhất quán với tổng VAT theo nhóm thuế.

## **Nhóm 8. Báo cáo doanh thu**

### **8.1.&#x20;**`reports_weekly_sales()`

Chức năng: Tổng hợp doanh thu trong một tuần.

Khai báo:

```
reports_weekly_sales(
    p_week_start DATE,
    p_requested_by BIGINT
)
RETURNS TABLE(
    week_start DATE,
    week_end DATE,
    delivered_fulfillments BIGINT,
    orders_with_deliveries BIGINT,
    net_sales_vnd BIGINT,
    vat_amount_vnd BIGINT,
    gross_sales_vnd BIGINT,
    unbilled_deliveries BIGINT
)
```

Tham số:

- `p_week_start`: Ngày bắt đầu tuần.
- `p_requested_by`: Người yêu cầu báo cáo.

Điều kiện:

`p_week_start` phải là thứ Hai.

Function sử dụng:

- `fulfillments`
- `invoices`

Chỉ tính các fulfillment đã DELIVERED trong khoảng thời gian yêu cầu.

Kết quả:

| Trường                   | Ý nghĩa                     |
| ------------------------ | --------------------------- |
| `week_start`             | Ngày đầu tuần               |
| `week_end`               | Ngày cuối tuần              |
| `delivered_fulfillments` | Số lần giao hàng thành công |
| `orders_with_deliveries` | Số đơn có giao hàng         |
| `net_sales_vnd`          | Doanh thu chưa VAT          |
| `vat_amount_vnd`         | Tổng VAT                    |
| `gross_sales_vnd`        | Doanh thu gồm VAT           |
| `unbilled_deliveries`    | Số lần giao chưa có hóa đơn |

Điểm đáng chú ý: Function dùng `LEFT JOIN` hóa đơn, nên vẫn thống kê được các lần giao hàng đã hoàn thành nhưng chưa xuất hóa đơn.

# **PHẦN 4. Phân tích nghiệp vụ trả hàng và hoàn tiền**

Đây là nhóm có nhiều quy tắc nghiệp vụ nhất.

## **1. Quy trình tổng thể**

## **Quy trình trả hàng**

**Khách yêu cầu trả hàng**

`returns_request()`

**Chờ duyệt**

REQUESTED

**Quản lý duyệt**

`returns_approve()`

**Nhân viên kho kiểm tra**

`returns_inspect()`

**Hoàn tất trả hàng**

`returns_complete()`

**Nhập lại kho**

RETURN_RESTOCK

**Tạo yêu cầu hoàn tiền**

Refund

## **2.&#x20;**`returns_request()`

Chức năng: Khách hàng hoặc nhân viên tạo yêu cầu trả hàng.

Tham số:

```
returns_request(
    p_order_id BIGINT,
    p_items JSONB,
    p_reason TEXT,
    p_requested_by BIGINT
)
```

Ví dụ:

```
{
  "order_id": 100,
  "reason": "San pham bi loi",
  "items": [
    {
      "fulfillment_item_id": 501,
      "quantity": 1
    }
  ]
}
```

Các bước xử lý:

1. Kiểm tra đơn hàng.
2. Kiểm tra danh sách sản phẩm trả.
3. Kiểm tra lý do trả hàng.
4. Kiểm tra fulfillment item có thuộc đơn hàng không.
5. Kiểm tra fulfillment đã DELIVERED.
6. Kiểm tra đã phát hành hóa đơn.
7. Kiểm tra người yêu cầu có quyền.
8. Kiểm tra thời gian trả hàng không quá 30 ngày từ ngày giao.
9. Kiểm tra số lượng trả không vượt số lượng đã giao trừ số lượng đã yêu cầu trả trước đó.
10. Tạo `returns`.
11. Tạo `returns_items`.
12. Trả về `return_id`.

Điểm đáng chú ý: Function sử dụng `fulfillment_item_id`, không chỉ dùng `product_id`.

Lý do: Một đơn hàng có thể giao cùng một sản phẩm thành nhiều lần. Hệ thống cần biết khách trả sản phẩm thuộc lần giao nào.

## **3.&#x20;**`returns_approve()`

Chức năng: Quản lý duyệt hoặc từ chối yêu cầu trả hàng.

```
returns_approve(
    p_return_id BIGINT,
    p_approved BOOLEAN,
    p_actor BIGINT
)
```

Nếu:

```
p_approved = TRUE
```

Trạng thái chuyển sang:

`APPROVED`.

Nếu:

```
p_approved = FALSE
```

Trạng thái chuyển sang:

`REJECTED`.

Chỉ ADMIN hoặc MANAGER được duyệt.

Function chỉ cho phép xử lý yêu cầu đang ở trạng thái REQUESTED.

## **4.&#x20;**`returns_inspect()`

Chức năng: Nhân viên kho kiểm tra tình trạng sản phẩm khách trả.

Tham số:

```
returns_inspect(
    p_return_id BIGINT,
    p_inspection JSONB,
    p_actor BIGINT
)
```

Ví dụ:

```
{
  "return_id": 10,
  "inspection": [
    {
      "return_item_id": 20,
      "restock_quantity": 1,
      "result": "RESTOCKABLE"
    },
    {
      "return_item_id": 21,
      "restock_quantity": 0,
      "result": "NOT_RESTOCKABLE"
    }
  ]
}
```

Giải thích:

- `return_item_id`: Dòng sản phẩm trả.
- `restock_quantity`: Số lượng đủ điều kiện nhập kho.
- `result`: Kết quả kiểm tra.

Function kiểm tra:

1. Người kiểm tra có quyền ADMIN, MANAGER hoặc WAREHOUSE.
2. Dữ liệu inspection phải là JSON array.
3. Số lượng nhập lại không vượt số lượng trả.
4. Nếu NOT_RESTOCKABLE thì số lượng nhập kho phải bằng 0.
5. Không được trùng return_item_id.
6. Phải kiểm tra đầy đủ tất cả các dòng trả hàng.
7. Cập nhật thông tin kiểm tra.
8. Chuyển trạng thái đơn trả thành INSPECTED.

## **5.&#x20;**`returns_complete()`

Nghiệp vụ tổng hợp

Chức năng: Hoàn tất trả hàng, nhập lại kho và tính số tiền cần hoàn cho khách.

Đây là function cần học kỹ vì nó kết nối ba nghiệp vụ:

- Trả hàng.
- Quản lý tồn kho.
- Hoàn tiền.

Luồng xử lý:

1. Kiểm tra quyền ADMIN hoặc MANAGER.
2. Kiểm tra return đang INSPECTED.
3. Khóa đơn hàng.
4. Đọc từng dòng trả hàng.
5. Tính giá trị hàng trả dựa trên hóa đơn.
6. Nếu có số lượng đủ điều kiện nhập lại kho, tăng `on_hand_qty`.
7. Ghi `inventory_movements` loại `RETURN_RESTOCK`.
8. Tính tổng giá trị hàng trả.
9. Cập nhật trạng thái return thành COMPLETED.
10. Tính số tiền khách đã thanh toán.
11. Tính số tiền đã hoàn.
12. Tính số tiền đang chờ hoàn.
13. Tính số tiền còn phải thu sau trả hàng.
14. Nếu khách đã trả thừa so với số tiền còn phải thu, tạo refund.
15. Tính lại payment status.

### **Ví dụ**

Khách mua 2 sản phẩm, tổng tiền 42,9 triệu.

Khách đã thanh toán đủ.

Sau đó khách trả lại 1 sản phẩm, giá trị sau VAT là 21,45 triệu.

Giả sử sản phẩm được nhập lại kho.

Kết quả:

- `inventory_balances.on_hand_qty` tăng 1.
- `inventory_movements` ghi `RETURN_RESTOCK`.
- `returns.return_status` thành COMPLETED.
- `returns.return_value_vnd` được cập nhật.
- Nếu cần hoàn tiền, tạo bản ghi trong `refunds`.

Điểm quan trọng: Không phải cứ trả hàng là lập tức hoàn tiền toàn bộ. Function tính toán dựa trên số tiền đã thanh toán, số tiền đã hoàn và giá trị đơn hàng còn phải thu.

Văn bản đã dán (1)(1).txt

## **6. Ba function quản lý hoàn tiền**

### **6.1.&#x20;**`refunds_request_overpayment()`

Chức năng: Tạo yêu cầu hoàn tiền khi khách thanh toán thừa.

```
refunds_request_overpayment(
    p_order_id BIGINT,
    p_amount_vnd BIGINT,
    p_idempotency_key TEXT,
    p_actor BIGINT
)
```

Function:

1. Kiểm tra ADMIN hoặc MANAGER.
2. Kiểm tra số tiền hoàn lớn hơn 0.
3. Kiểm tra đơn hàng hợp lệ.
4. Tạo `source_key` từ order ID và idempotency key.
5. Kiểm tra đã tạo yêu cầu hoàn trước đó chưa.
6. Tính tổng tiền đã thanh toán.
7. Tính tiền đã hoàn.
8. Tính tiền đang chờ hoàn.
9. Tính giá trị hàng đã trả.
10. Xác định số tiền thanh toán thừa có thể hoàn.
11. Kiểm tra số tiền yêu cầu không vượt số tiền có thể hoàn.
12. INSERT vào `refunds`.

### **6.2.&#x20;**`refunds_process_method()`

Chức năng: Chọn phương thức hoàn tiền.

```
refunds_process_method(
    p_refund_id BIGINT,
    p_method TEXT,
    p_actor BIGINT
)
```

Chỉ chấp nhận:

- CASH.
- BANK_TRANSFER.

Trạng thái:

`PENDING_METHOD` → `PENDING_PROCESSING`.

### **6.3.&#x20;**`refunds_complete()`

Chức năng: Xác nhận đã thực hiện hoàn tiền thành công.

```
refunds_complete(
    p_refund_id BIGINT,
    p_actor BIGINT
)
```

Điều kiện:

- Người thực hiện có ADMIN hoặc MANAGER.
- Yêu cầu hoàn tiền đang PENDING_PROCESSING.
- Đã có phương thức hoàn tiền.

Sau đó:

- Chuyển trạng thái thành PROCESSED.
- Ghi thời gian hoàn.
- Ghi người thực hiện.
- Gọi `payments_refresh_status()`.

Như vậy, hoàn tiền cũng có vòng đời riêng, không được chuyển thẳng từ yêu cầu sang hoàn thành.

# **PHẦN 5. Quản lý kho và điều chuyển kho**

Nhóm này gồm 3 function.

## **1.&#x20;**`inventory_adjust()`

Chức năng: Điều chỉnh số lượng tồn kho khi kiểm kê hoặc phát hiện sai lệch.

Khai báo:

```
inventory_adjust(
    p_product_id BIGINT,
    p_location_id BIGINT,
    p_quantity_delta NUMERIC,
    p_reason TEXT,
    p_actor BIGINT
)
```

| Tham số            | Ý nghĩa                 |
| ------------------ | ----------------------- |
| `p_product_id`     | Sản phẩm                |
| `p_location_id`    | Kho                     |
| `p_quantity_delta` | Số lượng tăng hoặc giảm |
| `p_reason`         | Lý do điều chỉnh        |
| `p_actor`          | Người thực hiện         |

Ví dụ:

Kho đang có 100 chiếc iPhone nhưng kiểm kê thực tế chỉ còn 98.

Gọi:

```
SELECT sales.inventory_adjust(
    1,
    2,
    -2,
    'STOCKTAKE_LOSS',
    5
);
```

Kết quả:

- `on_hand_qty`: 100 → 98.
- `reserved_qty`: Không thay đổi.
- `inventory_movements`: Thêm một bản ghi điều chỉnh -2.

Nếu tăng kho:

```
SELECT sales.inventory_adjust(
    1,
    2,
    5,
    'STOCKTAKE_FOUND',
    5
);
```

Số lượng tồn tăng thêm 5.

**Quy tắc bảo vệ quan trọng:**

```
IF v_balance.on_hand_qty + p_quantity_delta
   < v_balance.reserved_qty
THEN
    RAISE EXCEPTION ...
END IF;
```

Ví dụ:

- On hand = 100.
- Reserved = 30.
- Bạn muốn điều chỉnh giảm 80.

Kết quả còn 20, thấp hơn số lượng đang giữ 30.

Function từ chối thao tác vì có thể ảnh hưởng đến các đơn hàng đã xác nhận.

## **2.&#x20;**`stock_transfers_dispatch()`

Chức năng: Xuất hàng khỏi kho nguồn để điều chuyển sang kho khác.

```
stock_transfers_dispatch(
    p_stock_transfer_id BIGINT,
    p_actor BIGINT
)
```

Ví dụ:

Điều chuyển 20 chiếc iPhone từ Kho A sang Kho B.

Function thực hiện:

1. Kiểm tra quyền ADMIN, MANAGER hoặc WAREHOUSE.
2. Kiểm tra phiếu điều chuyển đang DRAFT.
3. Đọc các dòng hàng trong `stock_transfers_items`.
4. Kiểm tra tồn khả dụng tại kho nguồn.
5. Khóa dòng tồn kho.
6. Trừ `on_hand_qty` ở kho nguồn.
7. Ghi `inventory_movements` với `TRANSFER_OUT`.
8. Chuyển phiếu điều chuyển thành DISPATCHED.
9. Lưu người xuất và thời gian xuất.

Ví dụ:

| Kho A     | Trước | Sau |
| --------- | ----- | --- |
| On hand   | 100   | 80  |
| Reserved  | 20    | 20  |
| Available | 80    | 60  |

## **3.&#x20;**`stock_transfers_receive()`

Chức năng: Xác nhận kho đích đã nhận hàng điều chuyển.

```
stock_transfers_receive(
    p_stock_transfer_id BIGINT,
    p_actor BIGINT
)
```

Các bước:

1. Kiểm tra quyền.
2. Kiểm tra phiếu đang DISPATCHED.
3. Đọc các sản phẩm trong phiếu.
4. Tạo bản ghi `inventory_balances` nếu chưa tồn tại.
5. Khóa số dư kho đích.
6. Tăng `on_hand_qty`.
7. Ghi `inventory_movements` loại `TRANSFER_IN`.
8. Chuyển trạng thái phiếu thành RECEIVED.
9. Lưu người nhận và thời gian nhận.

Ví dụ:

| Kho B     | Trước | Sau |
| --------- | ----- | --- |
| On hand   | 50    | 70  |
| Reserved  | 10    | 10  |
| Available | 40    | 60  |

Như vậy:

**Luồng điều chuyển kho**

**Kho A**

# **100**

Trước điều chuyển

**Kho B**

# **50**

Trước điều chuyển

**Điều chuyển 20 sản phẩm**

**Kho A**

# **80**

Sau xuất kho

**Kho B**

# **70**

Sau nhận hàng

Giả sử điều chuyển đủ 20 sản phẩm, không thất thoát trong quá trình vận chuyển.

Một điểm cần chú ý khi đọc code: Ở thời điểm DISPATCHED, hệ thống đã trừ hàng khỏi kho nguồn nhưng chưa cộng vào kho đích. Đây là cách quản lý hàng đang vận chuyển ở mức đơn giản. Schema hiện tại chưa thể hiện một số dư riêng cho hàng đang đi đường.

# **PHẦN 6. Phân tích PROCEDURE&#x20;**`sales_process_command()`

Điểm kết nối giữa Java và PostgreSQL

Đây là phần đặc biệt quan trọng đối với dự án bạn đang học.

## **1. Khai báo**

```
CREATE PROCEDURE sales_process_command(
    IN p_cmd TEXT,
    IN p_json_input JSONB,
    IN p_actor_id BIGINT,
    INOUT p_cursor REFCURSOR
)
```

Giải thích:

| Tham số        | Ý nghĩa                     |
| -------------- | --------------------------- |
| `p_cmd`        | Tên nghiệp vụ cần thực hiện |
| `p_json_input` | Dữ liệu đầu vào dạng JSON   |
| `p_actor_id`   | Người đang thực hiện        |
| `p_cursor`     | Con trỏ trả kết quả         |

Ví dụ:

```
CALL sales.sales_process_command(
    'sales_order__open',
    '{"channel":"ONLINE","customer_id":10,"items":[{"product_id":1,"quantity":2}]}'::jsonb,
    10,
    'sales_command_cursor'
);
```

Sau khi gọi procedure, cần đọc dữ liệu từ cursor:

```
FETCH ALL FROM sales_command_cursor;
```

Việc mở và đọc cursor cần được thực hiện trong cùng transaction/session PostgreSQL.

## **2. CASE hoạt động như thế nào?**

Trong procedure có cấu trúc:

```
CASE p_cmd

    WHEN 'sales_order__open' THEN
        ...

    WHEN 'sales_order__confirm' THEN
        ...

    WHEN 'payment__record' THEN
        ...

    WHEN 'fulfillment__dispatch' THEN
        ...

    ELSE
        RAISE EXCEPTION ...

END CASE;
```

Nghĩa là:

- Nếu command là `sales_order__open`, gọi function tạo đơn.
- Nếu command là `sales_order__confirm`, gọi function xác nhận đơn.
- Nếu command là `payment__record`, gọi function thanh toán.
- Nếu command không tồn tại, trả về lỗi Unknown Sales Management command.

## **3. Bảng đối chiếu command với function**

Đây là bảng bạn nên lưu lại để sử dụng khi phát triển Java.

| Command Java gửi              | Function PostgreSQL được gọi  |
| ----------------------------- | ----------------------------- |
| `product_price__propose`      | `products_propose_price`      |
| `product_price__approve`      | `products_approve_price`      |
| `sales_order__open`           | `sales_open_order`            |
| `sales_order__confirm`        | `sales_confirm_order`         |
| `sales_order__cancel`         | `sales_cancel_order`          |
| `payment__record`             | `payments_record`             |
| `fulfillment__dispatch`       | `fulfillments_dispatch`       |
| `fulfillment__mark_delivered` | `fulfillments_mark_delivered` |
| `invoice__issue`              | `invoices_issue`              |
| `sales_report__weekly`        | `reports_weekly_sales`        |
| `refund__request_overpayment` | `refunds_request_overpayment` |
| `refund__process_method`      | `refunds_process_method`      |
| `refund__complete`            | `refunds_complete`            |
| `sales_return__request`       | `returns_request`             |
| `sales_return__approve`       | `returns_approve`             |
| `sales_return__inspect`       | `returns_inspect`             |
| `sales_return__complete`      | `returns_complete`            |
| `inventory__adjust`           | `inventory_adjust`            |
| `stock_transfer__dispatch`    | `stock_transfers_dispatch`    |
| `stock_transfer__receive`     | `stock_transfers_receive`     |

Lưu ý: `inventory_expire_online_orders()` không được gọi qua CASE trong procedure này. Nó là function riêng, có thể được Java Scheduler hoặc một tiến trình khác gọi trực tiếp.

Văn bản đã dán (1)(1).txt

# **PHẦN 7. Tổng hợp các function ghi và đọc bảng nào**

Đây là phần rất hữu ích khi bạn cần tìm nguyên nhân lỗi trong database.

| Function                         | Bảng đọc chính                                                                 | Bảng ghi/cập nhật chính                                                                                         |
| -------------------------------- | ------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------- |
| `auth_require_role`              | auth_users, auth_roles, auth_user_roles                                        | Không ghi                                                                                                       |
| `payments_refresh_status`        | sales_orders, payments, refunds, returns, fulfillments, invoices               | sales_orders                                                                                                    |
| `sales_open_order`               | products, products_prices, products_tax_rates, promotions, promotions_products | sales_orders, sales_order_items, sales_order_status_history                                                     |
| `products_propose_price`         | products                                                                       | products_prices                                                                                                 |
| `products_approve_price`         | products_prices                                                                | products_prices                                                                                                 |
| `sales_confirm_order`            | sales_orders, sales_order_items, locations, inventory_balances                 | inventory_balances, inventory_reservations, sales_orders, sales_order_status_history                            |
| `sales_cancel_order`             | sales_orders, inventory_reservations, payments, refunds, fulfillments          | inventory_balances, inventory_reservations, sales_orders, refunds, sales_order_status_history                   |
| `payments_record`                | sales_orders, payments                                                         | payments, sales_orders                                                                                          |
| `inventory_expire_online_orders` | sales_orders, payments, inventory_reservations, refunds                        | sales_orders, inventory_balances, inventory_reservations, refunds, sales_order_status_history                   |
| `fulfillments_dispatch`          | sales_orders, sales_order_items, inventory_reservations, inventory_balances    | fulfillments, fulfillments_items, inventory_reservations, inventory_balances, inventory_movements, sales_orders |
| `fulfillments_mark_delivered`    | fulfillments, sales_order_items, fulfillments_items                            | fulfillments, sales_orders, sales_order_status_history                                                          |
| `invoices_issue`                 | fulfillments, fulfillments_items, sales_order_items                            | invoices, invoices_items, invoices_tax_summaries, sales_orders                                                  |
| `reports_weekly_sales`           | fulfillments, invoices                                                         | Không ghi                                                                                                       |
| `refunds_request_overpayment`    | sales_orders, payments, refunds, returns                                       | refunds, sales_orders                                                                                           |
| `refunds_process_method`         | refunds                                                                        | refunds                                                                                                         |
| `refunds_complete`               | refunds                                                                        | refunds, sales_orders                                                                                           |
| `returns_request`                | sales_orders, customers, fulfillments, invoices, returns                       | returns, returns_items                                                                                          |
| `returns_approve`                | returns                                                                        | returns                                                                                                         |
| `returns_inspect`                | returns, returns_items                                                         | returns, returns_items                                                                                          |
| `returns_complete`               | returns, returns_items, fulfillments, invoices_items, payments, refunds        | returns, returns_items, inventory_balances, inventory_movements, refunds, sales_orders                          |
| `inventory_adjust`               | inventory_balances                                                             | inventory_balances, inventory_movements                                                                         |
| `stock_transfers_dispatch`       | stock_transfers, stock_transfers_items, inventory_balances                     | stock_transfers, inventory_balances, inventory_movements                                                        |
| `stock_transfers_receive`        | stock_transfers, stock_transfers_items, inventory_balances                     | stock_transfers, inventory_balances, inventory_movements                                                        |

Bảng này giúp bạn xác định ngay function nào cần kiểm tra khi dữ liệu trong một bảng bị sai.

# **PHẦN 8. Những kỹ thuật Backend quan trọng người viết functions đã sử dụng**

Tôi muốn bạn đặc biệt chú ý các kỹ thuật dưới đây. Đây là những kiến thức có thể gặp khi làm Backend Developer thực tế.

| Kỹ thuật             | Ý nghĩa                                 | Ví dụ trong file                 |
| -------------------- | --------------------------------------- | -------------------------------- |
| `FOR UPDATE`         | Khóa dòng để tránh cập nhật tranh chấp  | `sales_confirm_order`            |
| `FOR SHARE`          | Khóa chia sẻ khi đọc dữ liệu giá/thuế   | `sales_open_order`               |
| `SKIP LOCKED`        | Bỏ qua bản ghi đang bị worker khác khóa | `inventory_expire_online_orders` |
| `JSONB`              | Nhận danh sách dữ liệu JSON từ Java     | `sales_open_order`               |
| `jsonb_to_recordset` | Chuyển JSON array thành các dòng SQL    | `fulfillments_dispatch`          |
| `RAISE EXCEPTION`    | Phát sinh lỗi nghiệp vụ                 | Hầu hết các function             |
| `COALESCE`           | Thay NULL bằng giá trị mặc định         | Tính tiền                        |
| `RETURNING`          | Lấy ID vừa INSERT/UPDATE                | Tạo đơn, tạo hóa đơn             |
| `CTE`                | Tổ chức truy vấn nhiều bước             | Tính VAT                         |
| `row_number()`       | Đánh số thứ tự trong nhóm               | Phân bổ VAT                      |
| `ON CONFLICT`        | Xử lý dữ liệu bị trùng khóa             | Tạo số dư tồn kho                |
| `idempotency_key`    | Chống xử lý request trùng               | Thanh toán, hoàn tiền            |

## **1. Hiểu rõ FOR UPDATE**

Ví dụ:

```
SELECT *
FROM sales.inventory_balances
WHERE product_id = 1
  AND location_id = 2
FOR UPDATE;
```

Giả sử tồn kho còn 5 chiếc.

Hai khách hàng cùng đặt 4 chiếc gần như đồng thời.

Nếu cả hai cùng đọc số lượng 5 mà không có cơ chế khóa, cả hai đều có thể nghĩ rằng còn đủ hàng.

`FOR UPDATE` khóa dòng tồn kho trong quá trình transaction xử lý. Transaction khác phải chờ hoặc không thể lấy dòng đó theo cách cập nhật thông thường.

Khi transaction đầu hoàn tất, transaction sau mới tiếp tục và kiểm tra số lượng mới nhất.

## **2. Hiểu rõ RAISE EXCEPTION**

Ví dụ:

```
IF v_remaining > 0 THEN
    RAISE EXCEPTION USING
        ERRCODE = 'P1003',
        MESSAGE = 'Insufficient available stock';
END IF;
```

Đây là cách database chủ động báo lỗi nghiệp vụ.

Một số mã lỗi trong file:

| Mã lỗi  | Ý nghĩa theo cách sử dụng trong file                               |
| ------- | ------------------------------------------------------------------ |
| `P1001` | Dữ liệu đầu vào hoặc trạng thái không hợp lệ                       |
| `P1002` | Không tìm thấy đối tượng hoặc dữ liệu nghiệp vụ cần thiết          |
| `P1003` | Không đủ tồn kho                                                   |
| `P1004` | Không được phép thanh toán ở trạng thái hiện tại                   |
| `P1005` | Lỗi liên quan dữ liệu thanh toán hoặc hoàn tiền trùng khác dữ liệu |
| `P1006` | Quá thời hạn trả hàng                                              |
| `P1007` | Không có quyền                                                     |
| `P1008` | Số lượng hoặc số tiền vượt giới hạn nghiệp vụ                      |

Khi Java gọi procedure, cần bắt lỗi từ PostgreSQL và chuyển thành response API phù hợp.

# **PHẦN 9. Một số điểm cần lưu ý khi review code**

Tôi thấy có một số vấn đề đáng kiểm tra thêm. Đây là các điểm cần xác minh trước khi đưa hệ thống vào sử dụng thực tế, không phải kết luận rằng database đang chạy sai.

| Vấn đề          | Giải thích                                                                                                                  |
| --------------- | --------------------------------------------------------------------------------------------------------------------------- |
| Thanh toán      | `payments_record` tạo bản ghi thanh toán, nhưng file chưa thể hiện tích hợp xác thực giao dịch thực tế từ ngân hàng.        |
| Hoàn tiền       | `refunds_complete` đánh dấu PROCESSED; cần bảo đảm việc chuyển tiền thực tế đã thành công trước khi gọi function.           |
| Hủy đơn         | `sales_cancel_order` tự tạo yêu cầu refund nhưng cần kiểm tra quy trình chọn phương thức và hoàn tiền tiếp theo.            |
| Hết hạn đơn     | Cần có Scheduler hoặc worker gọi `inventory_expire_online_orders` định kỳ.                                                  |
| Điều chuyển kho | Hàng DISPATCHED chưa được theo dõi trong một bảng tồn kho đang vận chuyển riêng.                                            |
| Quyền truy cập  | Một số function có kiểm tra role, nhưng cần review toàn bộ quyền EXECUTE của PostgreSQL và cách Java xác định `p_actor_id`. |
| Trả hàng        | Nên kiểm tra kỹ các trường hợp nhiều yêu cầu trả đồng thời cho cùng một dòng fulfillment item.                              |
| VAT             | Cần kiểm tra chính sách làm tròn, thuế suất và yêu cầu hóa đơn thực tế áp dụng cho doanh nghiệp.                            |

Một lưu ý kỹ thuật nữa: các function thay đổi nhiều bảng cần được gọi trong transaction phù hợp. Khi function phát sinh exception, PostgreSQL sẽ hủy các thay đổi trong transaction hiện tại nếu transaction bị rollback. Không nên để Java bắt lỗi rồi tiếp tục commit các thao tác dở dang.

# **PHẦN 10. Tôi khuyên bạn học functions theo thứ tự nào?**

Đừng cố đọc 24 function một lúc. Bạn nên đi theo luồng thực tế của hệ thống.

## **Lộ trình đọc và thực hành functions**

1. **Ngày 1 – Hiểu cách gọi database**
   - `sales_process_command`
   - `auth_require_role`
   - Hiểu JSONB, REFCURSOR.
   - Thực hành gọi procedure bằng DataGrip.
2. **Ngày 2 – Tạo đơn hàng**
   - `products_propose_price`
   - `products_approve_price`
   - `sales_open_order`

   Tập trung hiểu cách lấy giá, tính khuyến mãi, tính VAT và INSERT dữ liệu.
3. **Ngày 3 – Xác nhận và thanh toán**
   - `sales_confirm_order`
   - `sales_cancel_order`
   - `payments_record`
   - `payments_refresh_status`

   Tập trung transaction, khóa dòng và idempotency.
4. **Ngày 4 – Kho và giao hàng**
   - `fulfillments_dispatch`
   - `fulfillments_mark_delivered`
   - `inventory_adjust`
   - `stock_transfers_dispatch`
   - `stock_transfers_receive`
5. **Ngày 5 – Hóa đơn và báo cáo**
   - `invoices_issue`
   - `reports_weekly_sales`
6. **Ngày 6 – Trả hàng và hoàn tiền**
   - `returns_request`
   - `returns_approve`
   - `returns_inspect`
   - `returns_complete`
   - Ba function refunds.
7. **Ngày 7 – Tự triển khai lại**

   Tự xây dựng một nghiệp vụ tương tự bằng Java Spring Boot, gọi PostgreSQL và kiểm tra dữ liệu bằng DataGrip.

# **PHẦN 11. Bài thực hành đầu tiên tôi muốn bạn làm**

Tôi đề xuất bắt đầu bằng `sales_open_order()` vì đây là nghiệp vụ kết nối rất nhiều bảng.

Hãy thử chạy theo từng bước trong DataGrip.

**Bước 1. Kiểm tra sản phẩm:**

```
SELECT *
FROM sales.products
WHERE product_id = 1;
```

**Bước 2. Kiểm tra giá đã duyệt:**

```
SELECT *
FROM sales.products_prices
WHERE product_id = 1
  AND approval_status = 'APPROVED';
```

**Bước 3. Kiểm tra thuế:**

```
SELECT *
FROM sales.products_tax_rates;
```

**Bước 4. Kiểm tra chương trình khuyến mãi:**

```
SELECT *
FROM sales.promotions_products
WHERE product_id = 1;
```

**Bước 5. Tạo đơn hàng thử nghiệm:**

Chỉ thực hiện trên database local/test và bảo đảm `customer_id`, `created_by` tồn tại, đúng quyền, sản phẩm có giá và thuế còn hiệu lực.

```
BEGIN;

SELECT *
FROM sales.sales_open_order(
    'ONLINE',
    10,
    10,
    '[{"product_id":1,"quantity":2}]'::jsonb,
    NULL,
    'Test order'
);

-- Kiểm tra dữ liệu vừa tạo trước khi quyết định.
-- ROLLBACK nếu chỉ thử nghiệm.
ROLLBACK;
```

**Bước 6. Tự kiểm tra 3 bảng:**

```
SELECT *
FROM sales.sales_orders
ORDER BY order_id DESC
LIMIT 5;

SELECT *
FROM sales.sales_order_items
ORDER BY order_item_id DESC
LIMIT 5;

SELECT *
FROM sales.sales_order_status_history
ORDER BY history_id DESC
LIMIT 5;
```

## **Kết luận: Điều quan trọng nhất bạn cần hiểu**

Trong dự án này, người viết đã chia nghiệp vụ thành các function nhỏ, mỗi function đảm nhiệm một nhiệm vụ cụ thể.

Bạn có thể hình dung:

- `sales_open_order`: Tạo đơn.
- `sales_confirm_order`: Xác nhận và giữ hàng.
- `payments_record`: Ghi nhận thanh toán.
- `fulfillments_dispatch`: Xuất hàng.
- `fulfillments_mark_delivered`: Xác nhận giao hàng.
- `invoices_issue`: Xuất hóa đơn.
- `returns_complete`: Hoàn tất trả hàng.
- `refunds_complete`: Hoàn tiền.

**Một lời khuyên quan trọng:** Đừng chỉ học thuộc function làm gì. Hãy tập thói quen đọc code và tự trả lời 5 câu hỏi:

1. Function nhận đầu vào gì?
2. Nó kiểm tra những điều kiện nào?
3. Nó SELECT từ những bảng nào?
4. Nó INSERT hoặc UPDATE những bảng nào?
5. Sau khi chạy thành công, trạng thái nghiệp vụ thay đổi như thế nào?

Nếu trả lời được 5 câu này, bạn đã bắt đầu hiểu cách một Backend Developer phân tích và triển khai nghiệp vụ từ database.

Bước tiếp theo tôi muốn cùng bạn làm là **lấy riêng function&#x20;**`sales_open_order()`**&#x20;và phân tích từng đoạn SQL, từng câu lệnh, từng biến DECLARE, vòng lặp FOR, JOIN và cách truyền JSONB từ Java xuống PostgreSQL**. Đây sẽ là bài học thực tế đầu tiên để bạn có thể tự viết một function nghiệp vụ tương tự cho dự án bán hàng của mình.