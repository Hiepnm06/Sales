const state = {
    csrf: "",
    user: null,
    products: [],
    cart: new Map(),
    tab: "products",
    locations: [],
    toastTimer: null
};

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
const role = (...codes) => (state.user?.roles || []).some((value) => codes.includes(value));
const money = (value) => `${Number(value || 0).toLocaleString("vi-VN")} ₫`;
const date = (value) => value ? new Date(value).toLocaleString("vi-VN") : "—";
const escapeHtml = (value) => String(value ?? "").replace(/[&<>"']/g, (char) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
}[char]));
const statusNames = {
    DRAFT: "Chờ xác nhận", CONFIRMED: "Đã xác nhận", PARTIALLY_FULFILLED: "Đang giao",
    FULFILLED: "Hoàn tất", CANCELLED: "Đã hủy", UNPAID: "Chưa thanh toán",
    PARTIALLY_PAID: "Thanh toán một phần", PAID: "Đã thanh toán", OVERPAID: "Thanh toán dư",
    DISPATCHED: "Đang vận chuyển", DELIVERED: "Đã giao", RECEIVED: "Đã nhận"
};

async function api(url, options = {}) {
    const headers = {...(options.headers || {})};
    if (options.body && !headers["Content-Type"]) headers["Content-Type"] = "application/json";
    if (options.method && options.method !== "GET") headers["X-CSRF-TOKEN"] = state.csrf;
    const response = await fetch(url, {credentials: "same-origin", ...options, headers});
    const payload = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(payload.message || "Không thể hoàn tất yêu cầu.");
    return payload;
}

function showToast(message) {
    const toast = $("#toast");
    toast.textContent = message;
    toast.classList.add("show");
    clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(() => toast.classList.remove("show"), 3200);
}

function setAuthMessage(message = "") {
    $("#authMessage").textContent = message;
}

async function initialize() {
    try {
        const csrf = await api("/api/auth/csrf");
        state.csrf = csrf.token;
        state.user = await api("/api/auth/me");
        showApp();
    } catch {
        showAuth();
    }
}

function showAuth() {
    $("#authView").classList.remove("hidden");
    $("#appView").classList.add("hidden");
    $("#accountArea").replaceChildren();
}

function showApp() {
    $("#authView").classList.add("hidden");
    $("#appView").classList.remove("hidden");
    const account = $("#accountArea");
    account.innerHTML = `<span>Xin chào, <strong>${escapeHtml(state.user.display_name)}</strong></span>
    <button class="button secondary small" data-action="logout" type="button">Đăng xuất</button>`;
    buildNav();
    renderTab(state.tab);
}

function buildNav() {
    const tabs = [{id: "products", label: "Sản phẩm"}];
    if (role("CUSTOMER")) tabs.push({id: "myOrders", label: "Đơn của tôi"});
    if (role("ADMIN", "MANAGER", "SALES", "WAREHOUSE")) tabs.push({id: "sales", label: "Đơn hàng"});
    if (role("ADMIN", "MANAGER", "WAREHOUSE")) tabs.push({id: "warehouse", label: "Kho vận"});
    if (role("ADMIN")) tabs.push({id: "staff", label: "Nhân viên"});
    $("#mainNav").innerHTML = tabs.map((tab) =>
        `<button class="nav-button ${state.tab === tab.id ? "active" : ""}" data-tab="${tab.id}" type="button">${tab.label}</button>`
    ).join("");
}

async function renderTab(tab) {
    state.tab = tab;
    buildNav();
    $("#mainMessage").textContent = "";
    const content = $("#content");
    content.innerHTML = '<div class="empty">Đang tải dữ liệu…</div>';
    try {
        if (tab === "products") await renderProducts();
        else if (tab === "myOrders" || tab === "sales") await renderOrders(tab === "sales");
        else if (tab === "warehouse") await renderWarehouse();
        else if (tab === "staff") await renderStaff();
    } catch (error) {
        content.innerHTML = '<div class="empty">Không tải được dữ liệu.</div>';
        $("#mainMessage").textContent = error.message;
    }
}

async function renderProducts() {
    state.products = await api("/api/products");
    const customer = role("CUSTOMER");
    const cards = state.products.map((product) => {
        const available = Number(product.available_qty || 0);
        const price = product.unit_price_vnd;
        const disabled = !customer || price == null || available <= 0;
        return `<article class="product-card">
      <div class="product-art" aria-hidden="true">${escapeHtml((product.product_name || "S").slice(0, 1).toUpperCase())}</div>
      <div class="product-body">
        <span class="category">${escapeHtml(product.category_name || "Sản phẩm")}</span>
        <h3>${escapeHtml(product.product_name)}</h3>
        <span class="category">Mã ${escapeHtml(product.sku)} · ${escapeHtml(product.unit_code)}</span>
        <div class="product-meta"><span class="price">${price == null ? "Liên hệ" : money(price)}</span><span class="stock">Còn ${escapeHtml(available)} ${escapeHtml(product.unit_code)}</span></div>
        ${customer ? `<div class="product-buy"><input type="number" min="0.001" step="0.001" value="1" aria-label="Số lượng ${escapeHtml(product.product_name)}">
          <button class="button primary" data-action="add-cart" data-id="${product.product_id}" ${disabled ? "disabled" : ""} type="button">Thêm vào giỏ</button></div>` : ""}
      </div>
    </article>`;
    }).join("");
    $("#content").innerHTML = `<div class="section-head"><div><h2>Sản phẩm nổi bật</h2><p>${state.products.length} sản phẩm đang kinh doanh</p></div>
      ${customer ? `<span class="status">${state.cart.size} mặt hàng trong giỏ</span>` : ""}</div>
    ${cards ? `<div class="product-grid">${cards}</div>` : '<div class="empty">Chưa có sản phẩm đang kinh doanh.</div>'}
    ${customer ? renderCart() : ""}`;
}

function renderCart() {
    const items = [...state.cart.entries()];
    const cartRows = items.map(([id, quantity]) => {
        const product = state.products.find((item) => Number(item.product_id) === Number(id));
        if (!product) return "";
        return `<tr><td>${escapeHtml(product.product_name)}<div class="category">${escapeHtml(product.sku)}</div></td>
      <td><input data-cart-quantity="${id}" type="number" min="0" step="0.001" value="${escapeHtml(quantity)}" aria-label="Số lượng"></td>
      <td>${money(Number(product.unit_price_vnd || 0) * Number(quantity))}</td>
      <td><button class="button danger small" data-action="remove-cart" data-id="${id}" type="button">Bỏ</button></td></tr>`;
    }).join("");
    const total = items.reduce((sum, [id, quantity]) => {
        const product = state.products.find((item) => Number(item.product_id) === Number(id));
        return sum + Number(product?.unit_price_vnd || 0) * Number(quantity);
    }, 0);
    return `<section class="panel cart-box"><div class="section-head"><div><h2>Giỏ hàng</h2><p>Giá và tồn kho sẽ được kiểm tra lại khi đặt hàng.</p></div><strong class="price">${money(total)}</strong></div>
    ${items.length ? `<div class="table-wrap"><table><thead><tr><th>Sản phẩm</th><th>Số lượng</th><th>Tạm tính</th><th></th></tr></thead><tbody>${cartRows}</tbody></table></div>
      <form class="form-grid" data-form="checkout" style="margin-top:18px">
        <h3>Thông tin giao hàng</h3>
        <div class="split-grid" style="margin:0">
          <label>Người nhận<input name="recipientName" required value="${escapeHtml(state.user.display_name)}"></label>
          <label>Số điện thoại<input name="phone" type="tel" required></label>
          <label>Địa chỉ<input name="addressLine" required></label>
          <label>Phường / xã<input name="ward"></label>
          <label>Quận / huyện<input name="district"></label>
          <label>Tỉnh / thành phố<input name="province" required></label>
        </div>
        <label>Ghi chú đơn hàng<textarea name="customerNote"></textarea></label>
        <p class="fine-print">Đơn hàng được giữ tồn theo chính sách hệ thống. Thanh toán sẽ được nhân viên xác nhận thủ công; trang này chưa kết nối cổng thanh toán.</p>
        <button class="button primary" type="submit">Đặt hàng · ${money(total)}</button>
      </form>` : '<div class="empty">Giỏ hàng đang trống.</div>'}</section>`;
}

async function renderOrders(staff) {
    const orders = await api("/api/orders");
    const heading = staff ? "Đơn hàng cần xử lý" : "Lịch sử mua hàng";
    const cards = orders.map((order) => orderCard(order, staff)).join("");
    $("#content").innerHTML = `<div class="section-head"><div><h2>${heading}</h2><p>${orders.length} đơn gần nhất</p></div></div>
    ${cards || '<div class="empty">Chưa có đơn hàng nào.</div>'}`;
}

function orderCard(order, staff) {
    const customer = order.customer_name || order.customer_name_snapshot;
    return `<article class="order-card" data-order-card="${order.order_id}">
    <div class="order-top"><div><strong>${escapeHtml(order.order_number)}</strong>
      <p>${staff && customer ? `${escapeHtml(customer)} · ` : ""}${date(order.opened_at)}</p></div>
      <div style="text-align:right"><div class="order-total">${money(order.estimated_total_vnd)}</div>
      <span class="status ${escapeHtml(order.order_status)}">${escapeHtml(statusNames[order.order_status] || order.order_status)}</span>
      <span class="status ${escapeHtml(order.payment_status)}">${escapeHtml(statusNames[order.payment_status] || order.payment_status)}</span></div></div>
    <div class="order-actions"><button class="button secondary small" data-action="order-detail" data-id="${order.order_id}" type="button">Chi tiết</button></div>
    <div class="detail-slot"></div>
  </article>`;
}

async function showOrderDetails(orderId) {
    const order = await api(`/api/orders/${orderId}`);
    const card = $(`[data-order-card="${orderId}"]`);
    const slot = $(".detail-slot", card);
    const isStaff = role("ADMIN", "MANAGER", "SALES", "WAREHOUSE");
    const items = order.items || [];
    const itemRows = items.map((item) => {
        const remaining = Math.max(0, Number(item.quantity) - Number(item.fulfilled_qty || 0));
        return `<tr><td>${escapeHtml(item.product_name_snapshot)}<div class="category">${escapeHtml(item.sku_snapshot)}</div></td>
      <td>${escapeHtml(item.quantity)} ${escapeHtml(item.unit_code_snapshot)}</td><td>${escapeHtml(item.fulfilled_qty || 0)}</td>
      ${isStaff ? `<td><input type="number" min="0" max="${remaining}" step="0.001" value="${remaining}" data-dispatch-item="${item.order_item_id}" aria-label="Số lượng xuất"></td>` : ""}</tr>`;
    }).join("");
    let dispatchSection = "";
    if (isStaff && !["DRAFT", "CANCELLED", "FULFILLED"].includes(order.order_status)) {
        const locations = await ensureLocations();
        dispatchSection = `<form class="inline-form" data-form="dispatch" data-id="${orderId}">
      <label>Xuất từ kho<select name="locationId" required>${locations.map((location) =>
            `<option value="${location.location_id}">${escapeHtml(location.location_name)}</option>`).join("")}</select></label>
      <label>Mã vận đơn<input name="trackingNumber"></label><button class="button primary" type="submit">Xuất giao hàng</button>
    </form>`;
    }
    const fulfillments = (order.fulfillments || []).map((fulfillment) =>
        `<div class="order-top" style="margin-top:9px"><span>${escapeHtml(fulfillment.location_name)} · ${escapeHtml(statusNames[fulfillment.fulfillment_status] || fulfillment.fulfillment_status)}
      ${fulfillment.tracking_number ? ` · Mã vận đơn ${escapeHtml(fulfillment.tracking_number)}` : ""}</span>
      ${isStaff && fulfillment.fulfillment_status === "DISPATCHED" ? `<button class="button subtle small" data-action="delivered" data-id="${fulfillment.fulfillment_id}" type="button">Xác nhận đã giao</button>` : ""}</div>`
    ).join("");
    slot.innerHTML = `<div class="detail-box"><h4>Sản phẩm trong đơn</h4>
    <div class="table-wrap"><table><thead><tr><th>Sản phẩm</th><th>Đặt</th><th>Đã xuất</th>${isStaff ? "<th>Xuất lần này</th>" : ""}</tr></thead><tbody>${itemRows}</tbody></table></div>
    ${order.shipping_address_snapshot ? `<p class="fine-print" style="margin-top:10px">Địa chỉ: ${escapeHtml(addressText(order.shipping_address_snapshot))}</p>` : ""}
    ${order.customer_note ? `<p class="fine-print">Ghi chú: ${escapeHtml(order.customer_note)}</p>` : ""}
    ${fulfillments ? `<h4 style="margin-top:15px">Vận chuyển</h4>${fulfillments}` : ""}
    ${isStaff ? staffOrderActions(order, dispatchSection) : ""}</div>`;
}

function staffOrderActions(order, dispatchSection) {
    const actions = [];
    if (order.order_status === "DRAFT") actions.push(`<button class="button subtle small" data-action="confirm-order" data-id="${order.order_id}" type="button">Xác nhận đơn</button>`);
    const unpaid = !["PAID", "OVERPAID"].includes(order.payment_status);
    const payment = unpaid && !["CANCELLED", "EXPIRED"].includes(order.order_status)
        ? `<form class="inline-form" data-form="payment" data-id="${order.order_id}">
        <label>Phương thức<select name="method"><option value="BANK_TRANSFER">Chuyển khoản</option><option value="CASH">Tiền mặt</option></select></label>
        <label>Số tiền (₫)<input name="amountVnd" type="number" min="1" step="1" value="${escapeHtml(order.estimated_total_vnd)}" required></label>
        <label>Mã tham chiếu<input name="externalReference"></label>
        <button class="button primary" type="submit">Xác nhận đã nhận tiền</button>
      </form><p class="fine-print">Chỉ dùng sau khi nhân viên đã kiểm tra tiền thực nhận.</p>` : "";
    return `<div class="order-actions">${actions.join("")}</div>${payment}${dispatchSection}`;
}

function addressText(address) {
    if (typeof address === "string") {
        try {
            address = JSON.parse(address);
        } catch {
            return address;
        }
    }
    return [address.recipient_name, address.phone, address.address_line, address.ward, address.district, address.province]
        .filter(Boolean).join(", ");
}

async function ensureLocations() {
    if (!state.locations.length) state.locations = await api("/api/locations");
    return state.locations;
}

async function renderWarehouse() {
    const [inventory, transfers, locations] = await Promise.all([
        api("/api/inventory"), api("/api/transfers"), ensureLocations()
    ]);
    const products = state.products.length ? state.products : await api("/api/products");
    state.products = products;
    const rows = inventory.map((item) => `<tr><td><strong>${escapeHtml(item.product_name)}</strong><div class="category">${escapeHtml(item.sku)}</div></td>
    <td>${escapeHtml(item.location_name)}</td><td>${escapeHtml(item.on_hand_qty)}</td><td>${escapeHtml(item.reserved_qty)}</td><td>${escapeHtml(item.available_qty)}</td>
    <td><button class="button secondary small" data-action="adjust" data-product="${item.product_id}" data-location="${item.location_id}" type="button">Điều chỉnh</button></td></tr>`).join("");
    const transferRows = transfers.map((item) => `<tr><td>${escapeHtml(item.transfer_number)}</td>
    <td>${escapeHtml(item.source_location)} → ${escapeHtml(item.destination_location)}</td>
    <td><span class="status ${escapeHtml(item.transfer_status)}">${escapeHtml(statusNames[item.transfer_status] || item.transfer_status)}</span></td>
    <td>${escapeHtml(transferItems(item.items))}</td><td>${transferActions(item)}</td></tr>`).join("");
    $("#content").innerHTML = `<div class="section-head"><div><h2>Tổng quan kho</h2><p>Tồn thực tế, tồn giữ cho đơn và lượng có thể sử dụng.</p></div></div>
    <div class="table-wrap"><table><thead><tr><th>Sản phẩm</th><th>Địa điểm</th><th>Tồn</th><th>Đang giữ</th><th>Khả dụng</th><th></th></tr></thead><tbody>
      ${rows || '<tr><td colspan="6">Chưa có số dư tồn kho.</td></tr>'}</tbody></table></div>
    <div class="split-grid">
      <section class="panel"><h3>Tạo phiếu chuyển kho</h3><form class="form-grid" data-form="transfer">
        <label>Kho đi<select name="sourceLocationId" required>${locations.map((location) => `<option value="${location.location_id}">${escapeHtml(location.location_name)}</option>`).join("")}</select></label>
        <label>Kho đến<select name="destinationLocationId" required>${locations.map((location) => `<option value="${location.location_id}">${escapeHtml(location.location_name)}</option>`).join("")}</select></label>
        <label>Sản phẩm<select name="productId" required>${products.map((product) => `<option value="${product.product_id}">${escapeHtml(product.product_name)} · ${escapeHtml(product.sku)}</option>`).join("")}</select></label>
        <label>Số lượng<input name="quantity" type="number" min="0.001" step="0.001" value="1" required></label>
        <button class="button primary" type="submit">Tạo phiếu nháp</button></form></section>
      <section class="panel"><h3>Quy trình chuyển kho</h3><p class="muted">Tạo phiếu → xuất khỏi kho nguồn → nhận tại kho đích. Mỗi bước sẽ ghi nhận người thao tác.</p>
        <p class="fine-print">Phiếu chỉ được xuất khi tồn khả dụng đủ số lượng đã khai báo.</p></section>
    </div>
    <div class="section-head"><div><h2>Phiếu chuyển kho</h2><p>${transfers.length} phiếu gần nhất</p></div></div>
    <div class="table-wrap"><table><thead><tr><th>Mã phiếu</th><th>Lộ trình</th><th>Trạng thái</th><th>Mặt hàng</th><th>Thao tác</th></tr></thead><tbody>${transferRows || '<tr><td colspan="5">Chưa có phiếu chuyển kho.</td></tr>'}</tbody></table></div>
    <div id="adjustPanel"></div>`;
}

async function renderStaff() {
    const staff = await api("/api/staff");
    const rows = staff.map((person) => `<tr><td>${escapeHtml(person.display_name)}</td><td>${escapeHtml(person.email)}</td>
    <td>${escapeHtml(person.roles || "")}</td><td>${person.is_active ? "Đang hoạt động" : "Đã khóa"}</td></tr>`).join("");
    $("#content").innerHTML = `<div class="section-head"><div><h2>Tài khoản nhân viên</h2><p>Chỉ quản trị viên mới có thể cấp quyền vận hành.</p></div></div>
    <div class="split-grid">
      <section class="panel"><h3>Tạo tài khoản nhân viên</h3><form class="form-grid" data-form="staff">
        <label>Họ tên<input name="displayName" required maxlength="200"></label>
        <label>Email<input name="email" type="email" required></label>
        <label>Mật khẩu<input name="password" type="password" minlength="10" maxlength="72" required></label>
        <label>Vai trò<select name="roleCode"><option value="SALES">Nhân viên bán hàng</option><option value="WAREHOUSE">Nhân viên kho</option><option value="MANAGER">Quản lý</option></select></label>
        <button class="button primary" type="submit">Tạo tài khoản</button>
      </form></section>
      <section class="panel"><h3>Cấp quyền có kiểm soát</h3><p class="muted">Tài khoản khách hàng không thể tự chọn quyền nhân viên. Vai trò ADMIN chỉ được tạo qua cấu hình khởi tạo máy chủ.</p></section>
    </div>
    <div class="table-wrap"><table><thead><tr><th>Họ tên</th><th>Email</th><th>Vai trò</th><th>Trạng thái</th></tr></thead><tbody>${rows || '<tr><td colspan="4">Chưa có nhân viên.</td></tr>'}</tbody></table></div>`;
}

function transferItems(value) {
    if (typeof value === "string") {
        try {
            value = JSON.parse(value);
        } catch {
            return "";
        }
    }
    return (value || []).map((item) => `${escapeHtml(item.product_name)} × ${escapeHtml(item.quantity)}`).join(", ");
}

function transferActions(item) {
    if (item.transfer_status === "DRAFT") return `<button class="button subtle small" data-action="transfer-dispatch" data-id="${item.stock_transfer_id}" type="button">Xuất kho</button>`;
    if (item.transfer_status === "DISPATCHED") return `<button class="button primary small" data-action="transfer-receive" data-id="${item.stock_transfer_id}" type="button">Xác nhận nhận</button>`;
    return "—";
}

function showAdjustment(productId, locationId) {
    const product = state.products.find((item) => Number(item.product_id) === Number(productId));
    $("#adjustPanel").innerHTML = `<form class="inline-form" data-form="adjustment">
    <strong>${escapeHtml(product?.product_name || `Sản phẩm #${productId}`)}</strong>
    <input type="hidden" name="productId" value="${productId}"><input type="hidden" name="locationId" value="${locationId}">
    <label>Điều chỉnh (+ nhập / − xuất)<input name="quantityDelta" type="number" step="0.001" required></label>
    <label>Lý do<input name="reason" required></label><button class="button primary" type="submit">Lưu điều chỉnh</button>
    <button class="button secondary" data-action="close-adjust" type="button">Đóng</button></form>`;
    $("#adjustPanel").scrollIntoView({behavior: "smooth", block: "center"});
}

async function handleClick(event) {
    const tab = event.target.closest("[data-tab]");
    if (tab) return renderTab(tab.dataset.tab);
    const button = event.target.closest("[data-action]");
    if (!button) return;
    const {action, id} = button.dataset;
    try {
        if (action === "logout") {
            await api("/api/auth/logout", {method: "POST"});
            state.user = null;
            state.cart.clear();
            await initialize();
        } else if (action === "add-cart") {
            const input = button.parentElement.querySelector("input");
            const quantity = Number(input.value);
            if (!Number.isFinite(quantity) || quantity <= 0) throw new Error("Số lượng phải lớn hơn 0.");
            state.cart.set(Number(id), (state.cart.get(Number(id)) || 0) + quantity);
            renderProducts();
            showToast("Đã thêm sản phẩm vào giỏ.");
        } else if (action === "remove-cart") {
            state.cart.delete(Number(id));
            renderProducts();
        } else if (action === "order-detail") {
            const slot = $(".detail-slot", button.closest(".order-card"));
            if (slot.innerHTML) slot.innerHTML = "";
            else await showOrderDetails(id);
        } else if (action === "confirm-order") {
            await api(`/api/orders/${id}/confirm`, {method: "POST"});
            showToast("Đã xác nhận đơn hàng.");
            await renderTab(state.tab);
        } else if (action === "delivered") {
            await api(`/api/fulfillments/${id}/delivered`, {method: "POST"});
            showToast("Đã cập nhật trạng thái giao hàng.");
            await renderTab(state.tab);
        } else if (action === "adjust") {
            showAdjustment(button.dataset.product, button.dataset.location);
        } else if (action === "close-adjust") {
            $("#adjustPanel").innerHTML = "";
        } else if (action === "transfer-dispatch" || action === "transfer-receive") {
            const actionPath = action === "transfer-dispatch" ? "dispatch" : "receive";
            await api(`/api/transfers/${id}/${actionPath}`, {method: "POST"});
            showToast(actionPath === "dispatch" ? "Đã xuất chuyển kho." : "Đã nhận hàng chuyển kho.");
            await renderTab("warehouse");
        }
    } catch (error) {
        showToast(error.message);
    }
}

async function handleSubmit(event) {
    const form = event.target.closest("form[data-form]");
    if (!form) return;
    event.preventDefault();
    const values = Object.fromEntries(new FormData(form).entries());
    const type = form.dataset.form;
    const submitButton = $("button[type=submit]", form);
    if (submitButton) submitButton.disabled = true;
    try {
        if (type === "checkout") {
            const items = [...state.cart.entries()].map(([productId, quantity]) => ({productId, quantity}));
            const body = {
                items,
                shippingAddress: {
                    recipientName: values.recipientName, phone: values.phone, addressLine: values.addressLine,
                    ward: values.ward, district: values.district, province: values.province
                },
                customerNote: values.customerNote
            };
            const order = await api("/api/orders", {method: "POST", body: JSON.stringify(body)});
            state.cart.clear();
            showToast(`Đặt hàng thành công: ${order.order_number}`);
            await renderTab("myOrders");
        } else if (type === "payment") {
            await api(`/api/orders/${form.dataset.id}/payments`, {
                method: "POST",
                body: JSON.stringify({
                    method: values.method,
                    amountVnd: Number(values.amountVnd),
                    externalReference: values.externalReference
                })
            });
            showToast("Đã ghi nhận khoản thanh toán.");
            await renderTab(state.tab);
        } else if (type === "dispatch") {
            const items = $$("[data-dispatch-item]", form.closest(".order-card")).map((input) => ({
                orderItemId: Number(input.dataset.dispatchItem), quantity: Number(input.value)
            })).filter((item) => item.quantity > 0);
            await api(`/api/orders/${form.dataset.id}/dispatch`, {
                method: "POST",
                body: JSON.stringify({
                    locationId: Number(values.locationId),
                    trackingNumber: values.trackingNumber,
                    items
                })
            });
            showToast("Đã xuất hàng giao khách.");
            await renderTab(state.tab);
        } else if (type === "adjustment") {
            await api("/api/inventory/adjust", {
                method: "POST",
                body: JSON.stringify({
                    productId: Number(values.productId), locationId: Number(values.locationId),
                    quantityDelta: Number(values.quantityDelta), reason: values.reason
                })
            });
            showToast("Đã cập nhật tồn kho.");
            await renderTab("warehouse");
        } else if (type === "transfer") {
            await api("/api/transfers", {
                method: "POST",
                body: JSON.stringify({
                    sourceLocationId: Number(values.sourceLocationId),
                    destinationLocationId: Number(values.destinationLocationId),
                    items: [{productId: Number(values.productId), quantity: Number(values.quantity)}]
                })
            });
            showToast("Đã tạo phiếu chuyển kho nháp.");
            await renderTab("warehouse");
        } else if (type === "staff") {
            await api("/api/staff", {method: "POST", body: JSON.stringify(values)});
            showToast("Đã tạo tài khoản nhân viên.");
            await renderTab("staff");
        }
    } catch (error) {
        showToast(error.message);
    } finally {
        if (submitButton?.isConnected) submitButton.disabled = false;
    }
}

function switchAuthTab(tab) {
    $$(".tab").forEach((button) => button.classList.toggle("active", button.dataset.authTab === tab));
    $("#loginForm").classList.toggle("hidden", tab !== "login");
    $("#registerForm").classList.toggle("hidden", tab !== "register");
    setAuthMessage();
}

async function handleAuthSubmit(event) {
    event.preventDefault();
    const form = event.target;
    const data = Object.fromEntries(new FormData(form).entries());
    try {
        const path = form.id === "loginForm" ? "/api/auth/login" : "/api/auth/register";
        state.user = await api(path, {method: "POST", body: JSON.stringify(data)});
        state.cart.clear();
        state.tab = "products";
        showApp();
    } catch (error) {
        setAuthMessage(error.message);
    }
}

document.addEventListener("click", handleClick);
document.addEventListener("submit", (event) => {
    if (event.target.matches("form#loginForm, form#registerForm")) handleAuthSubmit(event);
    else handleSubmit(event);
});
$(".tabs").addEventListener("click", (event) => {
    const button = event.target.closest("[data-auth-tab]");
    if (button) switchAuthTab(button.dataset.authTab);
});
$("#content").addEventListener("change", (event) => {
    const input = event.target.closest("[data-cart-quantity]");
    if (!input) return;
    const quantity = Number(input.value);
    if (quantity > 0) state.cart.set(Number(input.dataset.cartQuantity), quantity);
    else state.cart.delete(Number(input.dataset.cartQuantity));
    renderProducts();
});

initialize();
