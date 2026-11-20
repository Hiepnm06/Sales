-- Core Sales Management transaction functions.
-- Load sales_management_schema.sql before this file.
-- Functions never COMMIT; the Java caller owns the JDBC transaction.
-- Grant schema/table/function privileges only to the trusted backend database role.
-- The Java layer must derive p_actor from the authenticated principal, never request input.

CREATE OR REPLACE FUNCTION sales.auth_require_role(
    p_user_id BIGINT,
    p_allowed_roles TEXT[]
) RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM sales.auth_users u
        JOIN sales.auth_user_roles ur ON ur.user_id = u.user_id
        JOIN sales.auth_roles r ON r.role_id = ur.role_id
        WHERE u.user_id = p_user_id
          AND u.is_active
          AND r.role_code = ANY (p_allowed_roles)
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P1007',
            MESSAGE = 'User is not authorized for this operation';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.payments_refresh_status(
    p_order_id BIGINT
) RETURNS TEXT
LANGUAGE plpgsql
AS $$
DECLARE
    v_order sales.sales_orders%ROWTYPE;
    v_paid BIGINT;
    v_refunded BIGINT;
    v_pending_refund BIGINT;
    v_returned BIGINT;
    v_target BIGINT;
    v_status TEXT;
BEGIN
    SELECT * INTO v_order
    FROM sales.sales_orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order not found';
    END IF;

    SELECT COALESCE(SUM(amount_vnd), 0)::BIGINT INTO v_paid
    FROM sales.payments
    WHERE order_id = p_order_id AND payment_status = 'RECEIVED';

    SELECT COALESCE(SUM(amount_vnd), 0)::BIGINT INTO v_refunded
    FROM sales.refunds
    WHERE order_id = p_order_id AND refund_status = 'PROCESSED';

    SELECT COALESCE(SUM(amount_vnd), 0)::BIGINT INTO v_pending_refund
    FROM sales.refunds
    WHERE order_id = p_order_id
      AND refund_status IN ('PENDING_METHOD', 'PENDING_PROCESSING');

    SELECT COALESCE(SUM(return_value_vnd), 0)::BIGINT INTO v_returned
    FROM sales.returns
    WHERE order_id = p_order_id AND return_status = 'COMPLETED';

    IF v_order.order_status IN ('CANCELLED', 'EXPIRED') THEN
        v_target := 0;
    ELSIF v_order.order_status = 'FULFILLED'
       AND NOT EXISTS (
           SELECT 1
           FROM sales.fulfillments f
           LEFT JOIN sales.invoices i
             ON i.fulfillment_id = f.fulfillment_id
            AND i.invoice_status = 'ISSUED'
           WHERE f.order_id = p_order_id
             AND f.fulfillment_status = 'DELIVERED'
             AND i.invoice_id IS NULL
       ) THEN
        v_target := GREATEST(v_order.invoiced_total_vnd - v_returned, 0);
    ELSE
        v_target := GREATEST(v_order.estimated_total_vnd - v_returned, 0);
    END IF;

    IF v_pending_refund > 0 THEN
        v_status := 'REFUND_PENDING';
    ELSIF v_paid <= v_refunded AND v_refunded > 0 THEN
        v_status := 'REFUNDED';
    ELSIF v_paid - v_refunded = 0 THEN
        v_status := 'UNPAID';
    ELSIF v_paid - v_refunded > v_target THEN
        v_status := 'OVERPAID';
    ELSIF v_paid - v_refunded = v_target THEN
        v_status := CASE WHEN v_refunded > 0 THEN 'PARTIALLY_REFUNDED' ELSE 'PAID' END;
    ELSE
        v_status := CASE WHEN v_refunded > 0 THEN 'PARTIALLY_REFUNDED' ELSE 'PARTIALLY_PAID' END;
    END IF;

    UPDATE sales.sales_orders
    SET payment_status = v_status,
        updated_at = CURRENT_TIMESTAMP
    WHERE order_id = p_order_id;

    RETURN v_status;
END;
$$;

CREATE OR REPLACE FUNCTION sales.sales_open_order(
    p_channel TEXT,
    p_customer_id BIGINT,
    p_created_by BIGINT,
    p_items JSONB,
    p_shipping_address JSONB DEFAULT NULL,
    p_customer_note TEXT DEFAULT NULL
) RETURNS TABLE (
    order_id BIGINT,
    order_number TEXT,
    estimated_total_vnd BIGINT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_order_number TEXT;
    v_opened_at TIMESTAMPTZ := clock_timestamp();
    v_customer_user_id BIGINT;
    v_line RECORD;
    v_product RECORD;
    v_price RECORD;
    v_tax RECORD;
    v_promotion_id BIGINT;
    v_discount_per_unit BIGINT;
    v_line_discount BIGINT;
    v_line_net BIGINT;
    v_estimated_net BIGINT;
    v_estimated_vat BIGINT;
    v_estimated_total BIGINT;
BEGIN
    IF p_channel NOT IN ('STORE', 'ONLINE') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Unsupported order channel';
    END IF;
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order must contain at least one item';
    END IF;
    IF p_channel = 'ONLINE' AND p_customer_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Online orders require an authenticated customer';
    END IF;
    IF p_shipping_address IS NOT NULL AND jsonb_typeof(p_shipping_address) <> 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Shipping address must be a JSON object';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM sales.auth_users u
        WHERE u.user_id = p_created_by AND u.is_active
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Active order creator not found';
    END IF;
    IF p_channel = 'ONLINE' THEN
        PERFORM sales.auth_require_role(p_created_by, ARRAY['CUSTOMER']);
    ELSE
        PERFORM sales.auth_require_role(p_created_by, ARRAY['ADMIN', 'MANAGER', 'SALES']);
    END IF;
    IF p_customer_id IS NOT NULL THEN
        SELECT c.user_id INTO v_customer_user_id
        FROM sales.customers c
        WHERE c.customer_id = p_customer_id AND c.is_active;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Active customer not found';
        END IF;
        IF p_channel = 'ONLINE' AND v_customer_user_id IS DISTINCT FROM p_created_by THEN
            RAISE EXCEPTION USING ERRCODE = 'P1007', MESSAGE = 'Online customer must own the authenticated account';
        END IF;
    END IF;

    v_order_id := nextval(pg_get_serial_sequence('sales.sales_orders', 'order_id'));
    v_order_number := 'SO-' || to_char(v_opened_at, 'YYYYMMDD') || '-' || lpad(v_order_id::TEXT, 10, '0');

    INSERT INTO sales.sales_orders (
        order_id, order_number, channel, customer_id, created_by,
        opened_at, shipping_address_snapshot, customer_note
    ) VALUES (
        v_order_id, v_order_number, p_channel, p_customer_id, p_created_by,
        v_opened_at, p_shipping_address, p_customer_note
    );

    FOR v_line IN
        SELECT x.product_id, SUM(x.quantity)::NUMERIC(14, 3) AS quantity
        FROM jsonb_to_recordset(p_items) AS x(product_id BIGINT, quantity NUMERIC)
        GROUP BY x.product_id
        ORDER BY x.product_id
    LOOP
        IF v_line.product_id IS NULL OR v_line.quantity IS NULL OR v_line.quantity <= 0 THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Each item requires a product and positive quantity';
        END IF;

        SELECT p.product_id, p.sku, p.product_name, p.unit_code, p.tax_category_id
        INTO v_product
        FROM sales.products p
        WHERE p.product_id = v_line.product_id AND p.is_active;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'Product is not active or does not exist';
        END IF;

        SELECT pp.product_price_id, pp.unit_price_vnd
        INTO v_price
        FROM sales.products_prices pp
        WHERE pp.product_id = v_line.product_id
          AND pp.approval_status = 'APPROVED'
          AND pp.valid_from <= v_opened_at
          AND (pp.valid_to IS NULL OR pp.valid_to > v_opened_at)
        ORDER BY pp.valid_from DESC, pp.product_price_id DESC
        LIMIT 1
        FOR SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'No approved product price is effective at order opening';
        END IF;

        SELECT tr.tax_rate_id, tr.rate_percent
        INTO v_tax
        FROM sales.products_tax_rates tr
        WHERE tr.tax_category_id = v_product.tax_category_id
          AND tr.valid_from <= v_opened_at
          AND (tr.valid_to IS NULL OR tr.valid_to > v_opened_at)
        ORDER BY tr.valid_from DESC, tr.tax_rate_id DESC
        LIMIT 1
        FOR SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'No VAT rate is effective at order opening';
        END IF;

        v_promotion_id := NULL;
        v_discount_per_unit := 0;
        SELECT p.promotion_id, pp.discount_per_unit_vnd
        INTO v_promotion_id, v_discount_per_unit
        FROM sales.promotions p
        JOIN sales.promotions_products pp ON pp.promotion_id = p.promotion_id
        WHERE pp.product_id = v_line.product_id
          AND p.is_active
          AND p.valid_from <= v_opened_at
          AND p.valid_to > v_opened_at
        ORDER BY pp.discount_per_unit_vnd DESC, p.valid_to ASC, p.promotion_id ASC
        LIMIT 1;
        IF NOT FOUND THEN
            v_promotion_id := NULL;
            v_discount_per_unit := 0;
        END IF;

        IF v_discount_per_unit > v_price.unit_price_vnd THEN
            RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'Promotion discount cannot exceed the unit price';
        END IF;

        v_line_discount := round(v_line.quantity * v_discount_per_unit, 0)::BIGINT;
        v_line_net := round(v_line.quantity * v_price.unit_price_vnd, 0)::BIGINT - v_line_discount;

        INSERT INTO sales.sales_order_items (
            order_id, product_id, sku_snapshot, product_name_snapshot, unit_code_snapshot,
            quantity, unit_price_vnd, product_price_id, promotion_id,
            discount_per_unit_vnd, line_discount_vnd, line_net_vnd,
            tax_rate_id, vat_rate_snapshot
        ) VALUES (
            v_order_id, v_product.product_id, v_product.sku, v_product.product_name,
            v_product.unit_code, v_line.quantity, v_price.unit_price_vnd,
            v_price.product_price_id, v_promotion_id,
            v_discount_per_unit, v_line_discount, v_line_net,
            v_tax.tax_rate_id, v_tax.rate_percent
        );
    END LOOP;

    WITH line_base AS (
        SELECT oi.order_item_id,
               oi.vat_rate_snapshot,
               floor(oi.line_net_vnd * oi.vat_rate_snapshot / 100)::BIGINT AS base_vat,
               oi.line_net_vnd * oi.vat_rate_snapshot / 100
                   - floor(oi.line_net_vnd * oi.vat_rate_snapshot / 100) AS remainder
        FROM sales.sales_order_items oi
        WHERE oi.order_id = v_order_id
    ),
    group_total AS (
        SELECT vat_rate_snapshot,
               round(sum(line_net_vnd) * vat_rate_snapshot / 100, 0)::BIGINT AS target_vat,
               sum(floor(line_net_vnd * vat_rate_snapshot / 100))::BIGINT AS base_vat
        FROM sales.sales_order_items oi
        WHERE oi.order_id = v_order_id
        GROUP BY oi.vat_rate_snapshot
    ),
    ranked AS (
        SELECT b.order_item_id, b.base_vat, b.remainder,
               g.target_vat - g.base_vat AS extra_vnd,
               row_number() OVER (
                   PARTITION BY b.vat_rate_snapshot
                   ORDER BY b.remainder DESC, b.order_item_id
               ) AS allocation_rank
        FROM line_base b
        JOIN group_total g USING (vat_rate_snapshot)
    )
    UPDATE sales.sales_order_items oi
    SET estimated_vat_vnd = r.base_vat
        + CASE WHEN r.allocation_rank <= r.extra_vnd THEN 1 ELSE 0 END
    FROM ranked r
    WHERE oi.order_item_id = r.order_item_id;

    SELECT COALESCE(sum(line_net_vnd), 0)::BIGINT,
           COALESCE(sum(estimated_vat_vnd), 0)::BIGINT
    INTO v_estimated_net, v_estimated_vat
    FROM sales.sales_order_items
    WHERE sales.sales_order_items.order_id = v_order_id;

    v_estimated_total := v_estimated_net + v_estimated_vat;

    UPDATE sales.sales_orders
    SET estimated_net_vnd = v_estimated_net,
        estimated_vat_vnd = v_estimated_vat,
        estimated_total_vnd = v_estimated_total,
        updated_at = CURRENT_TIMESTAMP
    WHERE sales_orders.order_id = v_order_id;

    INSERT INTO sales.sales_order_status_history(order_id, old_status, new_status, changed_by, change_reason)
    VALUES (v_order_id, NULL, 'DRAFT', p_created_by, 'Order opened');

    RETURN QUERY SELECT v_order_id, v_order_number, v_estimated_total;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_propose_price(
    p_product_id BIGINT,
    p_unit_price_vnd BIGINT,
    p_valid_from TIMESTAMPTZ,
    p_proposed_by BIGINT
) RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_product_price_id BIGINT;
BEGIN
    PERFORM sales.auth_require_role(p_proposed_by, ARRAY['ADMIN', 'MANAGER', 'SALES']);

    IF p_unit_price_vnd < 0 OR p_valid_from IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Non-negative price and effective time are required';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sales.products p WHERE p.product_id = p_product_id AND p.is_active) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'Active product not found';
    END IF;

    INSERT INTO sales.products_prices (
        product_id, unit_price_vnd, valid_from, proposed_by
    ) VALUES (
        p_product_id, p_unit_price_vnd, p_valid_from, p_proposed_by
    )
    RETURNING product_price_id INTO v_product_price_id;

    RETURN v_product_price_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_approve_price(
    p_product_price_id BIGINT,
    p_approved_by BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_price sales.products_prices%ROWTYPE;
BEGIN
    PERFORM sales.auth_require_role(p_approved_by, ARRAY['ADMIN', 'MANAGER']);

    SELECT * INTO v_price
    FROM sales.products_prices
    WHERE product_price_id = p_product_price_id
    FOR UPDATE;

    IF NOT FOUND OR v_price.approval_status <> 'PENDING' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Price proposal is not pending';
    END IF;

    UPDATE sales.products_prices
    SET valid_to = v_price.valid_from
    WHERE product_id = v_price.product_id
      AND approval_status = 'APPROVED'
      AND valid_to IS NULL
      AND valid_from < v_price.valid_from;

    IF EXISTS (
        SELECT 1
        FROM sales.products_prices pp
        WHERE pp.product_id = v_price.product_id
          AND pp.approval_status = 'APPROVED'
          AND tstzrange(pp.valid_from, pp.valid_to, '[)')
              && tstzrange(v_price.valid_from, v_price.valid_to, '[)')
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Approved price validity overlaps another approved price';
    END IF;

    UPDATE sales.products_prices
    SET approval_status = 'APPROVED',
        approved_by = p_approved_by,
        approved_at = CURRENT_TIMESTAMP
    WHERE product_price_id = p_product_price_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.sales_confirm_order(
    p_order_id BIGINT,
    p_actor BIGINT
) RETURNS TABLE (
    confirmed_order_id BIGINT,
    order_status TEXT,
    expires_at TIMESTAMPTZ
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order sales.sales_orders%ROWTYPE;
    v_item sales.sales_order_items%ROWTYPE;
    v_location sales.locations%ROWTYPE;
    v_balance sales.inventory_balances%ROWTYPE;
    v_expires_at TIMESTAMPTZ;
    v_remaining NUMERIC(14, 3);
    v_take NUMERIC(14, 3);
BEGIN
    SELECT * INTO v_order
    FROM sales.sales_orders
    WHERE sales_orders.order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND OR v_order.order_status <> 'DRAFT' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Only draft orders can be confirmed';
    END IF;
    IF p_actor = v_order.created_by AND v_order.channel = 'ONLINE' THEN
        PERFORM sales.auth_require_role(p_actor, ARRAY['CUSTOMER']);
    ELSE
        PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'SALES']);
    END IF;

    FOR v_item IN
        SELECT *
        FROM sales.sales_order_items
        WHERE order_id = p_order_id
        ORDER BY order_item_id
    LOOP
        v_remaining := v_item.quantity;

        FOR v_location IN
            SELECT *
            FROM sales.locations
            WHERE is_active AND can_hold_stock
            ORDER BY allocation_priority ASC, location_id ASC
        LOOP
            EXIT WHEN v_remaining <= 0;

            INSERT INTO sales.inventory_balances(product_id, location_id)
            VALUES (v_item.product_id, v_location.location_id)
            ON CONFLICT (product_id, location_id) DO NOTHING;

            SELECT * INTO v_balance
            FROM sales.inventory_balances
            WHERE product_id = v_item.product_id
              AND location_id = v_location.location_id
            FOR UPDATE;

            v_take := LEAST(
                v_remaining,
                GREATEST(v_balance.on_hand_qty - v_balance.reserved_qty, 0)
            );

            IF v_take > 0 THEN
                INSERT INTO sales.inventory_reservations (
                    order_item_id, location_id, reserved_qty, expires_at
                ) VALUES (
                    v_item.order_item_id, v_location.location_id, v_take,
                    CASE WHEN v_order.channel = 'ONLINE'
                         THEN CURRENT_TIMESTAMP + INTERVAL '15 minutes'
                         ELSE NULL END
                );

                UPDATE sales.inventory_balances
                SET reserved_qty = reserved_qty + v_take,
                    updated_at = CURRENT_TIMESTAMP
                WHERE product_id = v_item.product_id
                  AND location_id = v_location.location_id;

                v_remaining := v_remaining - v_take;
            END IF;
        END LOOP;

        IF v_remaining > 0 THEN
            RAISE EXCEPTION USING ERRCODE = 'P1003',
                MESSAGE = 'Insufficient available stock for automatic allocation';
        END IF;
    END LOOP;

    v_expires_at := CASE
        WHEN v_order.channel = 'ONLINE' THEN CURRENT_TIMESTAMP + INTERVAL '15 minutes'
        ELSE NULL
    END;

    UPDATE sales.inventory_reservations ir
    SET expires_at = v_expires_at
    FROM sales.sales_order_items oi
    WHERE oi.order_id = p_order_id
      AND ir.order_item_id = oi.order_item_id;

    UPDATE sales.sales_orders
    SET order_status = 'CONFIRMED',
        confirmed_at = CURRENT_TIMESTAMP,
        expires_at = v_expires_at,
        updated_at = CURRENT_TIMESTAMP
    WHERE sales_orders.order_id = p_order_id;

    INSERT INTO sales.sales_order_status_history(order_id, old_status, new_status, changed_by, change_reason)
    VALUES (p_order_id, 'DRAFT', 'CONFIRMED', p_actor, 'Order confirmed and stock automatically allocated');

    RETURN QUERY SELECT p_order_id, 'CONFIRMED'::TEXT, v_expires_at;
END;
$$;

CREATE OR REPLACE FUNCTION sales.sales_cancel_order(
    p_order_id BIGINT,
    p_actor BIGINT,
    p_reason TEXT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_order sales.sales_orders%ROWTYPE;
    v_reservation RECORD;
    v_refund_due BIGINT;
BEGIN
    SELECT * INTO v_order
    FROM sales.sales_orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND OR v_order.order_status NOT IN ('DRAFT', 'CONFIRMED') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order cannot be cancelled in its current state';
    END IF;
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'SALES']);
    IF EXISTS (SELECT 1 FROM sales.fulfillments f WHERE f.order_id = p_order_id) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order with dispatched goods cannot be cancelled as a whole';
    END IF;

    FOR v_reservation IN
        SELECT ir.reservation_id, ir.order_item_id, ir.location_id,
               ir.reserved_qty - ir.fulfilled_qty - ir.released_qty AS remaining_qty,
               oi.product_id
        FROM sales.inventory_reservations ir
        JOIN sales.sales_order_items oi ON oi.order_item_id = ir.order_item_id
        WHERE oi.order_id = p_order_id
          AND ir.reservation_status IN ('ACTIVE', 'PARTIAL')
        ORDER BY ir.location_id, oi.product_id, ir.reservation_id
        FOR UPDATE OF ir
    LOOP
        IF v_reservation.remaining_qty > 0 THEN
            UPDATE sales.inventory_balances
            SET reserved_qty = reserved_qty - v_reservation.remaining_qty,
                updated_at = CURRENT_TIMESTAMP
            WHERE product_id = v_reservation.product_id
              AND location_id = v_reservation.location_id;

            UPDATE sales.inventory_reservations
            SET released_qty = released_qty + v_reservation.remaining_qty,
                reservation_status = 'RELEASED'
            WHERE reservation_id = v_reservation.reservation_id;
        END IF;
    END LOOP;

    UPDATE sales.sales_orders
    SET order_status = 'CANCELLED',
        updated_at = CURRENT_TIMESTAMP
    WHERE order_id = p_order_id;

    INSERT INTO sales.sales_order_status_history(order_id, old_status, new_status, changed_by, change_reason)
    VALUES (p_order_id, v_order.order_status, 'CANCELLED', p_actor, p_reason);

    SELECT GREATEST(
               COALESCE((SELECT sum(amount_vnd) FROM sales.payments
                         WHERE order_id = p_order_id AND payment_status = 'RECEIVED'), 0)
               - COALESCE((SELECT sum(amount_vnd) FROM sales.refunds
                           WHERE order_id = p_order_id AND refund_status <> 'CANCELLED'), 0),
               0
           )::BIGINT INTO v_refund_due;

    IF v_refund_due > 0 THEN
        INSERT INTO sales.refunds(order_id, refund_reason, amount_vnd, source_key)
        VALUES (p_order_id, 'OTHER', v_refund_due, 'CANCEL:' || p_order_id::TEXT)
        ON CONFLICT (source_key) DO NOTHING;
    END IF;

    PERFORM sales.payments_refresh_status(p_order_id);
END;
$$;

CREATE OR REPLACE FUNCTION sales.payments_record(
    p_order_id BIGINT,
    p_method TEXT,
    p_amount_vnd BIGINT,
    p_idempotency_key TEXT,
    p_external_reference TEXT,
    p_received_by BIGINT
) RETURNS TABLE (
    payment_id BIGINT,
    payment_status TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order sales.sales_orders%ROWTYPE;
    v_existing sales.payments%ROWTYPE;
    v_payment_id BIGINT;
    v_payment_status TEXT;
BEGIN
    SELECT * INTO v_order
    FROM sales.sales_orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order not found';
    END IF;
    IF v_order.channel = 'ONLINE'
       AND EXISTS (
           SELECT 1
           FROM sales.auth_users u
           JOIN sales.auth_user_roles ur ON ur.user_id = u.user_id
           JOIN sales.auth_roles r ON r.role_id = ur.role_id
           WHERE u.user_id = p_received_by
             AND u.is_active
             AND r.role_code = 'CUSTOMER'
       ) THEN
        IF p_received_by <> (
            SELECT c.user_id FROM sales.customers c WHERE c.customer_id = v_order.customer_id
        ) THEN
            RAISE EXCEPTION USING ERRCODE = 'P1007', MESSAGE = 'Customer cannot pay another customer''s order';
        END IF;
    ELSE
        PERFORM sales.auth_require_role(p_received_by, ARRAY['ADMIN', 'MANAGER', 'SALES']);
    END IF;
    IF v_order.order_status IN ('CANCELLED', 'EXPIRED') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1004', MESSAGE = 'Payment is not allowed for cancelled or expired orders';
    END IF;
    IF v_order.order_status = 'DRAFT' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1004', MESSAGE = 'Order must be confirmed before payment';
    END IF;
    IF v_order.channel = 'ONLINE' AND v_order.expires_at IS NOT NULL
       AND v_order.expires_at <= CURRENT_TIMESTAMP THEN
        RAISE EXCEPTION USING ERRCODE = 'P1004', MESSAGE = 'Online order payment window has expired';
    END IF;
    IF p_method NOT IN ('CASH', 'BANK_TRANSFER') OR p_amount_vnd IS NULL OR p_amount_vnd <= 0
       OR p_idempotency_key IS NULL OR btrim(p_idempotency_key) = '' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Valid method, positive amount, and idempotency key are required';
    END IF;

    SELECT * INTO v_existing
    FROM sales.payments
    WHERE order_id = p_order_id AND idempotency_key = p_idempotency_key;

    IF FOUND THEN
        IF v_existing.amount_vnd <> p_amount_vnd OR v_existing.payment_method <> p_method THEN
            RAISE EXCEPTION USING ERRCODE = 'P1005', MESSAGE = 'Idempotency key was already used with different payment data';
        END IF;
        v_payment_id := v_existing.payment_id;
    ELSE
        INSERT INTO sales.payments (
            order_id, payment_method, amount_vnd, idempotency_key,
            external_reference, received_by
        ) VALUES (
            p_order_id, p_method, p_amount_vnd, p_idempotency_key,
            p_external_reference, p_received_by
        )
        RETURNING sales.payments.payment_id INTO v_payment_id;
    END IF;

    v_payment_status := sales.payments_refresh_status(p_order_id);
    IF v_payment_status IN ('PAID', 'OVERPAID') AND v_order.channel = 'ONLINE' THEN
        UPDATE sales.sales_orders
        SET expires_at = NULL,
            updated_at = CURRENT_TIMESTAMP
        WHERE sales_orders.order_id = p_order_id;
    END IF;
    RETURN QUERY SELECT v_payment_id, v_payment_status;
END;
$$;

CREATE OR REPLACE FUNCTION sales.inventory_expire_online_orders(
    p_batch_size INTEGER DEFAULT 100
) RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_order sales.sales_orders%ROWTYPE;
    v_reservation RECORD;
    v_paid BIGINT;
    v_refunds BIGINT;
    v_created INTEGER := 0;
    v_unpaid_refund BIGINT;
BEGIN
    IF p_batch_size IS NULL OR p_batch_size < 1 OR p_batch_size > 1000 THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Batch size must be between 1 and 1000';
    END IF;

    FOR v_order_id IN
        SELECT o.order_id
        FROM sales.sales_orders o
        WHERE o.channel = 'ONLINE'
          AND o.order_status = 'CONFIRMED'
          AND o.expires_at <= CURRENT_TIMESTAMP
          AND NOT EXISTS (
              SELECT 1 FROM sales.fulfillments f WHERE f.order_id = o.order_id
          )
        ORDER BY o.expires_at, o.order_id
        LIMIT p_batch_size
        FOR UPDATE SKIP LOCKED
    LOOP
        SELECT * INTO v_order
        FROM sales.sales_orders
        WHERE order_id = v_order_id
        FOR UPDATE;

        SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_paid
        FROM sales.payments
        WHERE order_id = v_order_id AND payment_status = 'RECEIVED';

        IF v_paid >= v_order.estimated_total_vnd THEN
            UPDATE sales.sales_orders
            SET expires_at = NULL,
                updated_at = CURRENT_TIMESTAMP
            WHERE order_id = v_order_id;
            CONTINUE;
        END IF;

        FOR v_reservation IN
            SELECT ir.reservation_id, ir.order_item_id, ir.location_id,
                   ir.reserved_qty - ir.fulfilled_qty - ir.released_qty AS remaining_qty,
                   oi.product_id
            FROM sales.inventory_reservations ir
            JOIN sales.sales_order_items oi ON oi.order_item_id = ir.order_item_id
            WHERE oi.order_id = v_order_id
              AND ir.reservation_status IN ('ACTIVE', 'PARTIAL')
            ORDER BY ir.location_id, oi.product_id, ir.reservation_id
            FOR UPDATE OF ir
        LOOP
            IF v_reservation.remaining_qty > 0 THEN
                UPDATE sales.inventory_balances
                SET reserved_qty = reserved_qty - v_reservation.remaining_qty,
                    updated_at = CURRENT_TIMESTAMP
                WHERE product_id = v_reservation.product_id
                  AND location_id = v_reservation.location_id;

                UPDATE sales.inventory_reservations
                SET released_qty = released_qty + v_reservation.remaining_qty,
                    reservation_status = 'RELEASED'
                WHERE reservation_id = v_reservation.reservation_id;
            END IF;
        END LOOP;

        UPDATE sales.sales_orders
        SET order_status = 'EXPIRED',
            updated_at = CURRENT_TIMESTAMP
        WHERE order_id = v_order_id;

        SELECT GREATEST(
                   v_paid - COALESCE((SELECT sum(amount_vnd) FROM sales.refunds
                                      WHERE order_id = v_order_id AND refund_status <> 'CANCELLED'), 0),
                   0
               )::BIGINT INTO v_unpaid_refund;

        IF v_unpaid_refund > 0 THEN
            INSERT INTO sales.refunds(order_id, refund_reason, amount_vnd, source_key)
            VALUES (v_order_id, 'ORDER_EXPIRED', v_unpaid_refund, 'EXPIRE:' || v_order_id::TEXT)
            ON CONFLICT (source_key) DO NOTHING;
        END IF;

        INSERT INTO sales.sales_order_status_history(order_id, old_status, new_status, change_reason)
        VALUES (v_order_id, 'CONFIRMED', 'EXPIRED', 'Online payment window expired');

        PERFORM sales.payments_refresh_status(v_order_id);
        v_created := v_created + 1;
    END LOOP;

    RETURN v_created;
END;
$$;

CREATE OR REPLACE FUNCTION sales.fulfillments_dispatch(
    p_order_id BIGINT,
    p_location_id BIGINT,
    p_fulfillment_type TEXT,
    p_items JSONB,
    p_actor BIGINT,
    p_tracking_number TEXT DEFAULT NULL
) RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_order sales.sales_orders%ROWTYPE;
    v_alloc RECORD;
    v_reservation RECORD;
    v_balance sales.inventory_balances%ROWTYPE;
    v_remaining NUMERIC(14, 3);
    v_take NUMERIC(14, 3);
    v_fulfillment_id BIGINT;
    v_total_order_qty NUMERIC(14, 3);
    v_total_dispatched_qty NUMERIC(14, 3);
    v_total_delivered_qty NUMERIC(14, 3);
    v_old_order_status TEXT;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'SALES', 'WAREHOUSE']);

    IF p_fulfillment_type NOT IN ('DELIVERY', 'STORE_HANDOVER')
       OR p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
       OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Valid fulfillment type and items are required';
    END IF;

    SELECT * INTO v_order
    FROM sales.sales_orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND OR v_order.order_status NOT IN ('CONFIRMED', 'PARTIALLY_FULFILLED') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order is not ready for fulfillment';
    END IF;
    IF v_order.channel = 'ONLINE' AND v_order.payment_status NOT IN ('PAID', 'OVERPAID') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1005', MESSAGE = 'Online orders must be fully paid before dispatch';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM sales.locations l
        WHERE l.location_id = p_location_id AND l.is_active AND l.can_hold_stock
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Fulfillment location is not active or cannot hold stock';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_items) AS x(order_item_id BIGINT, quantity NUMERIC)
        WHERE x.order_item_id IS NULL OR x.quantity IS NULL OR x.quantity <= 0
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Each fulfillment item requires an order item and positive quantity';
    END IF;

    FOR v_alloc IN
        SELECT x.order_item_id, sum(x.quantity)::NUMERIC(14, 3) AS quantity
        FROM jsonb_to_recordset(p_items) AS x(order_item_id BIGINT, quantity NUMERIC)
        GROUP BY x.order_item_id
        ORDER BY x.order_item_id
    LOOP
        IF NOT EXISTS (
            SELECT 1 FROM sales.sales_order_items oi
            WHERE oi.order_item_id = v_alloc.order_item_id AND oi.order_id = p_order_id
        ) THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Fulfillment item does not belong to this order';
        END IF;

        IF COALESCE((
            SELECT sum(ir.reserved_qty - ir.fulfilled_qty - ir.released_qty)
            FROM sales.inventory_reservations ir
            WHERE ir.order_item_id = v_alloc.order_item_id
              AND ir.location_id = p_location_id
              AND ir.reservation_status IN ('ACTIVE', 'PARTIAL')
        ), 0) < v_alloc.quantity THEN
            RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Fulfillment exceeds reserved quantity at this location';
        END IF;

        SELECT oi.quantity - COALESCE(sum(fi.quantity), 0)
        INTO v_remaining
        FROM sales.sales_order_items oi
        LEFT JOIN sales.fulfillments_items fi ON fi.order_item_id = oi.order_item_id
        LEFT JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
        WHERE oi.order_item_id = v_alloc.order_item_id
          AND (f.fulfillment_status IS DISTINCT FROM 'CANCELLED')
        GROUP BY oi.quantity;

        IF v_alloc.quantity > COALESCE(v_remaining, 0) THEN
            RAISE EXCEPTION USING ERRCODE = 'P1008', MESSAGE = 'Fulfillment quantity exceeds unfulfilled order quantity';
        END IF;
    END LOOP;

    FOR v_alloc IN
        SELECT oi.product_id, sum(x.quantity)::NUMERIC(14, 3) AS quantity
        FROM jsonb_to_recordset(p_items) AS x(order_item_id BIGINT, quantity NUMERIC)
        JOIN sales.sales_order_items oi ON oi.order_item_id = x.order_item_id
        GROUP BY oi.product_id
        ORDER BY oi.product_id
    LOOP
        SELECT * INTO v_balance
        FROM sales.inventory_balances ib
        WHERE ib.product_id = v_alloc.product_id AND ib.location_id = p_location_id
        FOR UPDATE;

        IF NOT FOUND OR v_balance.on_hand_qty < v_alloc.quantity
           OR v_balance.reserved_qty < v_alloc.quantity THEN
            RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Inventory balance does not cover fulfillment';
        END IF;
    END LOOP;

    INSERT INTO sales.fulfillments (
        order_id, location_id, fulfillment_type, fulfillment_status,
        tracking_number, created_by
    ) VALUES (
        p_order_id, p_location_id, p_fulfillment_type,
        CASE WHEN p_fulfillment_type = 'STORE_HANDOVER' THEN 'DELIVERED' ELSE 'DISPATCHED' END,
        p_tracking_number, p_actor
    )
    RETURNING fulfillment_id INTO v_fulfillment_id;

    IF p_fulfillment_type = 'STORE_HANDOVER' THEN
        UPDATE sales.fulfillments
        SET delivered_at = CURRENT_TIMESTAMP
        WHERE fulfillment_id = v_fulfillment_id;
    END IF;

    FOR v_alloc IN
        SELECT x.order_item_id, sum(x.quantity)::NUMERIC(14, 3) AS quantity
        FROM jsonb_to_recordset(p_items) AS x(order_item_id BIGINT, quantity NUMERIC)
        GROUP BY x.order_item_id
        ORDER BY x.order_item_id
    LOOP
        INSERT INTO sales.fulfillments_items(fulfillment_id, order_item_id, quantity)
        VALUES (v_fulfillment_id, v_alloc.order_item_id, v_alloc.quantity);

        v_remaining := v_alloc.quantity;

        FOR v_reservation IN
            SELECT ir.reservation_id,
                   ir.reserved_qty - ir.fulfilled_qty - ir.released_qty AS available_qty
            FROM sales.inventory_reservations ir
            WHERE ir.order_item_id = v_alloc.order_item_id
              AND ir.location_id = p_location_id
              AND ir.reservation_status IN ('ACTIVE', 'PARTIAL')
              AND ir.reserved_qty > ir.fulfilled_qty + ir.released_qty
            ORDER BY ir.reservation_id
            FOR UPDATE
        LOOP
            EXIT WHEN v_remaining <= 0;
            v_take := LEAST(v_remaining, v_reservation.available_qty);

            UPDATE sales.inventory_reservations
            SET fulfilled_qty = fulfilled_qty + v_take,
                reservation_status = CASE
                    WHEN fulfilled_qty + v_take + released_qty >= reserved_qty THEN 'CONSUMED'
                    ELSE 'PARTIAL'
                END
            WHERE reservation_id = v_reservation.reservation_id;

            v_remaining := v_remaining - v_take;
        END LOOP;

        IF v_remaining > 0 THEN
            RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Reservation changed during fulfillment';
        END IF;

        UPDATE sales.inventory_balances
        SET on_hand_qty = on_hand_qty - v_alloc.quantity,
            reserved_qty = reserved_qty - v_alloc.quantity,
            updated_at = CURRENT_TIMESTAMP
        WHERE product_id = (
            SELECT product_id FROM sales.sales_order_items WHERE order_item_id = v_alloc.order_item_id
        )
          AND location_id = p_location_id;

        INSERT INTO sales.inventory_movements (
            product_id, location_id, quantity_delta, movement_type,
            source_type, source_id, created_by
        )
        SELECT oi.product_id, p_location_id, -v_alloc.quantity, 'FULFILLMENT',
               'FULFILLMENT', v_fulfillment_id, p_actor
        FROM sales.sales_order_items oi
        WHERE oi.order_item_id = v_alloc.order_item_id;
    END LOOP;

    SELECT sum(quantity) INTO v_total_order_qty
    FROM sales.sales_order_items WHERE order_id = p_order_id;

    SELECT COALESCE(sum(fi.quantity), 0) INTO v_total_dispatched_qty
    FROM sales.fulfillments_items fi
    JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
    WHERE f.order_id = p_order_id AND f.fulfillment_status <> 'CANCELLED';

    SELECT COALESCE(sum(fi.quantity), 0) INTO v_total_delivered_qty
    FROM sales.fulfillments_items fi
    JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
    WHERE f.order_id = p_order_id AND f.fulfillment_status = 'DELIVERED';

    SELECT so.order_status INTO v_old_order_status
    FROM sales.sales_orders so
    WHERE so.order_id = p_order_id
    FOR UPDATE;

    UPDATE sales.sales_orders
    SET order_status = CASE
            WHEN v_total_delivered_qty >= v_total_order_qty THEN 'FULFILLED'
            WHEN v_total_dispatched_qty > 0 THEN 'PARTIALLY_FULFILLED'
            ELSE order_status
        END,
        updated_at = CURRENT_TIMESTAMP
    WHERE sales_orders.order_id = p_order_id;

    INSERT INTO sales.sales_order_status_history(order_id, old_status, new_status, changed_by, change_reason)
    SELECT p_order_id, v_old_order_status, so.order_status, p_actor, 'Fulfillment dispatched'
    FROM sales.sales_orders so
    WHERE so.order_id = p_order_id
      AND so.order_status <> v_old_order_status;

    RETURN v_fulfillment_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.fulfillments_mark_delivered(
    p_fulfillment_id BIGINT,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_total_order_qty NUMERIC(14, 3);
    v_total_delivered_qty NUMERIC(14, 3);
    v_old_order_status TEXT;
    v_new_order_status TEXT;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'SALES', 'WAREHOUSE']);

    SELECT f.order_id INTO v_order_id
    FROM sales.fulfillments f
    WHERE f.fulfillment_id = p_fulfillment_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Fulfillment not found';
    END IF;

    UPDATE sales.fulfillments
    SET fulfillment_status = 'DELIVERED',
        delivered_at = CURRENT_TIMESTAMP
    WHERE fulfillment_id = p_fulfillment_id
      AND fulfillment_status = 'DISPATCHED';

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Only dispatched fulfillment can be marked delivered';
    END IF;

    SELECT sum(quantity) INTO v_total_order_qty
    FROM sales.sales_order_items WHERE order_id = v_order_id;

    SELECT COALESCE(sum(fi.quantity), 0) INTO v_total_delivered_qty
    FROM sales.fulfillments_items fi
    JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
    WHERE f.order_id = v_order_id AND f.fulfillment_status = 'DELIVERED';

    SELECT order_status INTO v_old_order_status
    FROM sales.sales_orders WHERE order_id = v_order_id FOR UPDATE;

    v_new_order_status := CASE
        WHEN v_total_delivered_qty >= v_total_order_qty THEN 'FULFILLED'
        ELSE 'PARTIALLY_FULFILLED'
    END;

    UPDATE sales.sales_orders
    SET order_status = v_new_order_status,
        updated_at = CURRENT_TIMESTAMP
    WHERE order_id = v_order_id;

    IF v_old_order_status <> v_new_order_status THEN
        INSERT INTO sales.sales_order_status_history(order_id, old_status, new_status, changed_by, change_reason)
        VALUES (v_order_id, v_old_order_status, v_new_order_status, p_actor, 'Fulfillment delivery confirmed');
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.invoices_issue(
    p_fulfillment_id BIGINT,
    p_issued_by BIGINT
) RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_fulfillment sales.fulfillments%ROWTYPE;
    v_invoice_id BIGINT;
    v_invoice_number TEXT;
    v_net BIGINT;
    v_vat BIGINT;
BEGIN
    PERFORM sales.auth_require_role(p_issued_by, ARRAY['ADMIN', 'MANAGER', 'SALES']);

    SELECT * INTO v_fulfillment
    FROM sales.fulfillments
    WHERE fulfillment_id = p_fulfillment_id
    FOR UPDATE;

    IF NOT FOUND OR v_fulfillment.fulfillment_status <> 'DELIVERED' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Invoice can only be issued for delivered fulfillment';
    END IF;
    IF EXISTS (SELECT 1 FROM sales.invoices i WHERE i.fulfillment_id = p_fulfillment_id) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Fulfillment already has an invoice';
    END IF;

    v_invoice_id := nextval(pg_get_serial_sequence('sales.invoices', 'invoice_id'));
    v_invoice_number := 'INV-' || to_char(CURRENT_TIMESTAMP, 'YYYYMMDD') || '-'
                        || lpad(v_invoice_id::TEXT, 10, '0');

    INSERT INTO sales.invoices (
        invoice_id, invoice_number, order_id, fulfillment_id, issued_by
    ) VALUES (
        v_invoice_id, v_invoice_number, v_fulfillment.order_id, p_fulfillment_id, p_issued_by
    );

    INSERT INTO sales.invoices_items (
        invoice_id, fulfillment_item_id, product_id, sku_snapshot,
        product_name_snapshot, unit_code_snapshot, quantity, unit_price_vnd,
        discount_vnd, net_amount_vnd, vat_rate_snapshot, vat_amount_vnd, total_amount_vnd
    )
    SELECT v_invoice_id, fi.fulfillment_item_id, oi.product_id, oi.sku_snapshot,
           oi.product_name_snapshot, oi.unit_code_snapshot, fi.quantity, oi.unit_price_vnd,
           round(fi.quantity * oi.discount_per_unit_vnd, 0)::BIGINT,
           round(fi.quantity * oi.unit_price_vnd, 0)::BIGINT
               - round(fi.quantity * oi.discount_per_unit_vnd, 0)::BIGINT,
           oi.vat_rate_snapshot, 0, 0
    FROM sales.fulfillments_items fi
    JOIN sales.sales_order_items oi ON oi.order_item_id = fi.order_item_id
    WHERE fi.fulfillment_id = p_fulfillment_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Delivered fulfillment has no items';
    END IF;

    WITH exact_tax AS (
        SELECT ii.invoice_item_id, ii.vat_rate_snapshot, ii.net_amount_vnd,
               ii.net_amount_vnd * ii.vat_rate_snapshot / 100 AS exact_vat,
               floor(ii.net_amount_vnd * ii.vat_rate_snapshot / 100)::BIGINT AS base_vat
        FROM sales.invoices_items ii
        WHERE ii.invoice_id = v_invoice_id
    ),
    group_tax AS (
        SELECT vat_rate_snapshot,
               round(sum(net_amount_vnd) * vat_rate_snapshot / 100, 0)::BIGINT AS group_vat,
               sum(base_vat)::BIGINT AS base_vat
        FROM exact_tax
        GROUP BY vat_rate_snapshot
    ),
    ranked AS (
        SELECT e.invoice_item_id, e.base_vat,
               e.exact_vat - e.base_vat AS remainder,
               g.group_vat - g.base_vat AS extra_vnd,
               row_number() OVER (
                   PARTITION BY e.vat_rate_snapshot
                   ORDER BY e.exact_vat - e.base_vat DESC, e.invoice_item_id
               ) AS allocation_rank
        FROM exact_tax e
        JOIN group_tax g USING (vat_rate_snapshot)
    )
    UPDATE sales.invoices_items ii
    SET vat_amount_vnd = r.base_vat
            + CASE WHEN r.allocation_rank <= r.extra_vnd THEN 1 ELSE 0 END,
        total_amount_vnd = ii.net_amount_vnd + r.base_vat
            + CASE WHEN r.allocation_rank <= r.extra_vnd THEN 1 ELSE 0 END
    FROM ranked r
    WHERE ii.invoice_item_id = r.invoice_item_id;

    INSERT INTO sales.invoices_tax_summaries (
        invoice_id, vat_rate_snapshot, net_amount_vnd, vat_amount_vnd
    )
    SELECT v_invoice_id, ii.vat_rate_snapshot,
           sum(ii.net_amount_vnd)::BIGINT, sum(ii.vat_amount_vnd)::BIGINT
    FROM sales.invoices_items ii
    WHERE ii.invoice_id = v_invoice_id
    GROUP BY ii.vat_rate_snapshot;

    SELECT sum(net_amount_vnd)::BIGINT, sum(vat_amount_vnd)::BIGINT
    INTO v_net, v_vat
    FROM sales.invoices_tax_summaries
    WHERE invoice_id = v_invoice_id;

    UPDATE sales.invoices
    SET net_amount_vnd = v_net,
        vat_amount_vnd = v_vat,
        total_amount_vnd = v_net + v_vat
    WHERE invoice_id = v_invoice_id;

    UPDATE sales.sales_orders
    SET invoiced_total_vnd = (
            SELECT COALESCE(sum(i.total_amount_vnd), 0)
            FROM sales.invoices i
            WHERE i.order_id = v_fulfillment.order_id AND i.invoice_status = 'ISSUED'
        ),
        updated_at = CURRENT_TIMESTAMP
    WHERE order_id = v_fulfillment.order_id;

    PERFORM sales.payments_refresh_status(v_fulfillment.order_id);
    RETURN v_invoice_id;
END;
$$;

-- Date boundaries follow the PostgreSQL session TimeZone; configure it for the business timezone.
CREATE OR REPLACE FUNCTION sales.reports_weekly_sales(
    p_week_start DATE,
    p_requested_by BIGINT
) RETURNS TABLE (
    week_start DATE,
    week_end DATE,
    delivered_fulfillments BIGINT,
    orders_with_deliveries BIGINT,
    net_sales_vnd BIGINT,
    vat_amount_vnd BIGINT,
    gross_sales_vnd BIGINT,
    unbilled_deliveries BIGINT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_week_end DATE;
BEGIN
    PERFORM sales.auth_require_role(p_requested_by, ARRAY['ADMIN', 'MANAGER', 'SALES']);

    IF p_week_start IS NULL OR extract(isodow FROM p_week_start) <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Week start must be a Monday';
    END IF;

    v_week_end := p_week_start + 6;

    RETURN QUERY
    SELECT p_week_start,
           v_week_end,
           count(DISTINCT f.fulfillment_id)::BIGINT,
           count(DISTINCT f.order_id)::BIGINT,
           COALESCE(sum(i.net_amount_vnd), 0)::BIGINT,
           COALESCE(sum(i.vat_amount_vnd), 0)::BIGINT,
           COALESCE(sum(i.total_amount_vnd), 0)::BIGINT,
           count(DISTINCT f.fulfillment_id)
               FILTER (WHERE i.invoice_id IS NULL)
    FROM sales.fulfillments f
    LEFT JOIN sales.invoices i
      ON i.fulfillment_id = f.fulfillment_id
     AND i.invoice_status = 'ISSUED'
    WHERE f.fulfillment_status = 'DELIVERED'
      AND f.delivered_at >= p_week_start::TIMESTAMPTZ
      AND f.delivered_at < (p_week_start + 7)::TIMESTAMPTZ;
END;
$$;

CREATE OR REPLACE FUNCTION sales.refunds_request_overpayment(
    p_order_id BIGINT,
    p_amount_vnd BIGINT,
    p_idempotency_key TEXT,
    p_actor BIGINT
) RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_order sales.sales_orders%ROWTYPE;
    v_existing sales.refunds%ROWTYPE;
    v_paid BIGINT;
    v_refunded BIGINT;
    v_pending_refunds BIGINT;
    v_returns BIGINT;
    v_order_charge BIGINT;
    v_available_refund BIGINT;
    v_refund_id BIGINT;
    v_source_key TEXT;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER']);

    IF p_amount_vnd IS NULL OR p_amount_vnd <= 0
       OR btrim(COALESCE(p_idempotency_key, '')) = '' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Positive refund amount and idempotency key are required';
    END IF;

    SELECT * INTO v_order
    FROM sales.sales_orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND OR v_order.order_status IN ('CANCELLED', 'EXPIRED') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order is not eligible for an overpayment refund';
    END IF;

    v_source_key := 'OVERPAY:' || p_order_id::TEXT || ':' || btrim(p_idempotency_key);

    SELECT * INTO v_existing
    FROM sales.refunds
    WHERE source_key = v_source_key;

    IF FOUND THEN
        IF v_existing.amount_vnd <> p_amount_vnd THEN
            RAISE EXCEPTION USING ERRCODE = 'P1005', MESSAGE = 'Idempotency key was already used with a different refund amount';
        END IF;
        RETURN v_existing.refund_id;
    END IF;

    SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_paid
    FROM sales.payments
    WHERE order_id = p_order_id AND payment_status = 'RECEIVED';

    SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_refunded
    FROM sales.refunds
    WHERE order_id = p_order_id AND refund_status = 'PROCESSED';

    SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_pending_refunds
    FROM sales.refunds
    WHERE order_id = p_order_id
      AND refund_status IN ('PENDING_METHOD', 'PENDING_PROCESSING');

    SELECT COALESCE(sum(return_value_vnd), 0)::BIGINT INTO v_returns
    FROM sales.returns
    WHERE order_id = p_order_id AND return_status = 'COMPLETED';

    IF v_order.order_status = 'FULFILLED'
       AND NOT EXISTS (
           SELECT 1
           FROM sales.fulfillments f
           LEFT JOIN sales.invoices i
             ON i.fulfillment_id = f.fulfillment_id
            AND i.invoice_status = 'ISSUED'
           WHERE f.order_id = p_order_id
             AND f.fulfillment_status = 'DELIVERED'
             AND i.invoice_id IS NULL
       ) THEN
        v_order_charge := v_order.invoiced_total_vnd;
    ELSE
        v_order_charge := v_order.estimated_total_vnd;
    END IF;
    v_available_refund := GREATEST(
        v_paid - v_refunded - v_pending_refunds - GREATEST(v_order_charge - v_returns, 0),
        0
    );

    IF p_amount_vnd > v_available_refund THEN
        RAISE EXCEPTION USING ERRCODE = 'P1008', MESSAGE = 'Refund exceeds the available overpayment';
    END IF;

    INSERT INTO sales.refunds(
        order_id, refund_reason, amount_vnd, source_key, created_by
    ) VALUES (
        p_order_id, 'OTHER', p_amount_vnd, v_source_key, p_actor
    )
    RETURNING refund_id INTO v_refund_id;

    PERFORM sales.payments_refresh_status(p_order_id);
    RETURN v_refund_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.refunds_process_method(
    p_refund_id BIGINT,
    p_method TEXT,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER']);

    IF p_method NOT IN ('CASH', 'BANK_TRANSFER') THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Unsupported refund method';
    END IF;

    UPDATE sales.refunds
    SET refund_method = p_method,
        refund_status = 'PENDING_PROCESSING',
        processed_by = p_actor
    WHERE refund_id = p_refund_id
      AND refund_status = 'PENDING_METHOD';

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Refund is not awaiting method selection';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.refunds_complete(
    p_refund_id BIGINT,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER']);

    UPDATE sales.refunds
    SET refund_status = 'PROCESSED',
        processed_by = p_actor,
        processed_at = CURRENT_TIMESTAMP
    WHERE refund_id = p_refund_id
      AND refund_status = 'PENDING_PROCESSING'
      AND refund_method IS NOT NULL
    RETURNING order_id INTO v_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Refund is not ready for completion';
    END IF;

    PERFORM sales.payments_refresh_status(v_order_id);
END;
$$;

CREATE OR REPLACE FUNCTION sales.returns_request(
    p_order_id BIGINT,
    p_items JSONB,
    p_reason TEXT,
    p_requested_by BIGINT
) RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_return_id BIGINT;
    v_return_number TEXT;
    v_order_customer_user_id BIGINT;
    v_return RECORD;
BEGIN
    PERFORM 1 FROM sales.sales_orders
    WHERE order_id = p_order_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order not found';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
       OR jsonb_array_length(p_items) = 0 OR btrim(COALESCE(p_reason, '')) = '' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Return items and reason are required';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_items)
             AS x(fulfillment_item_id BIGINT, quantity NUMERIC)
        WHERE x.fulfillment_item_id IS NULL OR x.quantity IS NULL OR x.quantity <= 0
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Each return item requires a fulfillment item and positive quantity';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_items)
             AS x(fulfillment_item_id BIGINT, quantity NUMERIC)
        LEFT JOIN sales.fulfillments_items fi ON fi.fulfillment_item_id = x.fulfillment_item_id
        LEFT JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
        WHERE fi.fulfillment_item_id IS NULL
           OR f.order_id IS DISTINCT FROM p_order_id
           OR f.fulfillment_status <> 'DELIVERED'
           OR NOT EXISTS (
               SELECT 1 FROM sales.invoices i
               WHERE i.fulfillment_id = f.fulfillment_id AND i.invoice_status = 'ISSUED'
           )
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Return item must belong to a delivered and invoiced fulfillment for this order';
    END IF;

    SELECT c.user_id INTO v_order_customer_user_id
    FROM sales.sales_orders o
    LEFT JOIN sales.customers c ON c.customer_id = o.customer_id
    WHERE o.order_id = p_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Order not found';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM sales.auth_users u
        JOIN sales.auth_user_roles ur ON ur.user_id = u.user_id
        JOIN sales.auth_roles r ON r.role_id = ur.role_id
        WHERE u.user_id = p_requested_by AND u.is_active
          AND (
              r.role_code IN ('ADMIN', 'MANAGER', 'SALES')
              OR (r.role_code = 'CUSTOMER' AND u.user_id = v_order_customer_user_id)
          )
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1007', MESSAGE = 'User cannot request return for this order';
    END IF;

    FOR v_return IN
        SELECT x.fulfillment_item_id, sum(x.quantity)::NUMERIC(14, 3) AS quantity,
               fi.quantity AS fulfilled_quantity, f.delivered_at
        FROM jsonb_to_recordset(p_items)
             AS x(fulfillment_item_id BIGINT, quantity NUMERIC)
        JOIN sales.fulfillments_items fi ON fi.fulfillment_item_id = x.fulfillment_item_id
        JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
        JOIN sales.invoices i ON i.fulfillment_id = f.fulfillment_id AND i.invoice_status = 'ISSUED'
        WHERE f.order_id = p_order_id AND f.fulfillment_status = 'DELIVERED'
        GROUP BY x.fulfillment_item_id, fi.quantity, f.delivered_at
        ORDER BY x.fulfillment_item_id
    LOOP
        IF v_return.delivered_at < CURRENT_TIMESTAMP - INTERVAL '30 days' THEN
            RAISE EXCEPTION USING ERRCODE = 'P1006', MESSAGE = 'Return window has expired';
        END IF;

        IF v_return.quantity IS NULL OR v_return.quantity <= 0
           OR v_return.quantity + COALESCE((
               SELECT sum(ri.quantity)
               FROM sales.returns_items ri
               JOIN sales.returns sr ON sr.return_id = ri.return_id
               WHERE ri.fulfillment_item_id = v_return.fulfillment_item_id
                 AND sr.return_status NOT IN ('REJECTED', 'CANCELLED')
           ), 0) > v_return.fulfilled_quantity THEN
            RAISE EXCEPTION USING ERRCODE = 'P1008', MESSAGE = 'Return quantity exceeds delivered quantity';
        END IF;
    END LOOP;

    v_return_id := nextval(pg_get_serial_sequence('sales.returns', 'return_id'));
    v_return_number := 'RET-' || to_char(CURRENT_TIMESTAMP, 'YYYYMMDD') || '-'
                       || lpad(v_return_id::TEXT, 10, '0');

    INSERT INTO sales.returns (
        return_id, return_number, order_id, reason, requested_by
    ) VALUES (
        v_return_id, v_return_number, p_order_id, p_reason, p_requested_by
    );

    INSERT INTO sales.returns_items(return_id, fulfillment_item_id, quantity)
    SELECT v_return_id, x.fulfillment_item_id, sum(x.quantity)
    FROM jsonb_to_recordset(p_items)
         AS x(fulfillment_item_id BIGINT, quantity NUMERIC)
    GROUP BY x.fulfillment_item_id;

    RETURN v_return_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.returns_approve(
    p_return_id BIGINT,
    p_approved BOOLEAN,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_old_status TEXT;
    v_new_status TEXT;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER']);

    SELECT order_id, return_status INTO v_order_id, v_old_status
    FROM sales.returns
    WHERE return_id = p_return_id
    FOR UPDATE;

    IF NOT FOUND OR v_old_status <> 'REQUESTED' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Return is not awaiting approval';
    END IF;

    v_new_status := CASE WHEN p_approved THEN 'APPROVED' ELSE 'REJECTED' END;

    UPDATE sales.returns
    SET return_status = v_new_status,
        approved_by = p_actor,
        approved_at = CURRENT_TIMESTAMP
    WHERE return_id = p_return_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.returns_inspect(
    p_return_id BIGINT,
    p_inspection JSONB,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_item RECORD;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'WAREHOUSE']);

    IF p_inspection IS NULL OR jsonb_typeof(p_inspection) <> 'array' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Inspection results must be an array';
    END IF;

    PERFORM 1 FROM sales.returns
    WHERE return_id = p_return_id AND return_status = 'APPROVED'
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Only approved returns can be inspected';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_inspection)
             AS x(return_item_id BIGINT, restock_quantity NUMERIC, result TEXT)
        LEFT JOIN sales.returns_items ri
          ON ri.return_item_id = x.return_item_id AND ri.return_id = p_return_id
        WHERE ri.return_item_id IS NULL
           OR x.restock_quantity IS NULL
           OR x.restock_quantity < 0
           OR x.restock_quantity > ri.quantity
           OR x.result IS NULL
           OR x.result NOT IN ('RESTOCKABLE', 'NOT_RESTOCKABLE')
           OR (x.result = 'NOT_RESTOCKABLE' AND x.restock_quantity <> 0)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Invalid return inspection result';
    END IF;

    IF (
        SELECT count(*) FROM jsonb_to_recordset(p_inspection)
             AS x(return_item_id BIGINT, restock_quantity NUMERIC, result TEXT)
    ) <> (
        SELECT count(DISTINCT x.return_item_id)
        FROM jsonb_to_recordset(p_inspection)
             AS x(return_item_id BIGINT, restock_quantity NUMERIC, result TEXT)
    ) OR (
        SELECT count(DISTINCT x.return_item_id)
        FROM jsonb_to_recordset(p_inspection)
             AS x(return_item_id BIGINT, restock_quantity NUMERIC, result TEXT)
    ) <> (
        SELECT count(*) FROM sales.returns_items WHERE return_id = p_return_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Inspection must cover every return item';
    END IF;

    FOR v_item IN
        SELECT x.return_item_id, x.restock_quantity, x.result
        FROM jsonb_to_recordset(p_inspection)
             AS x(return_item_id BIGINT, restock_quantity NUMERIC, result TEXT)
    LOOP
        UPDATE sales.returns_items
        SET restock_quantity = v_item.restock_quantity,
            inspection_result = v_item.result
        WHERE return_item_id = v_item.return_item_id
          AND return_id = p_return_id;
    END LOOP;

    UPDATE sales.returns
    SET return_status = 'INSPECTED',
        inspected_by = p_actor,
        inspected_at = CURRENT_TIMESTAMP
    WHERE return_id = p_return_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.returns_complete(
    p_return_id BIGINT,
    p_actor BIGINT
) RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_return_value BIGINT;
    v_paid BIGINT;
    v_refunds BIGINT;
    v_pending_refunds BIGINT;
    v_prior_returns BIGINT;
    v_remaining_charge BIGINT;
    v_refund_due BIGINT;
    v_item RECORD;
    v_new_refund_id BIGINT;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER']);

    SELECT order_id INTO v_order_id
    FROM sales.returns
    WHERE return_id = p_return_id AND return_status = 'INSPECTED'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Return must be approved and inspected before completion';
    END IF;

    PERFORM 1 FROM sales.sales_orders
    WHERE order_id = v_order_id
    FOR UPDATE;

    FOR v_item IN
        SELECT ri.return_item_id, ri.fulfillment_item_id, ri.quantity, ri.restock_quantity,
               ii.total_amount_vnd, ii.quantity AS invoiced_quantity,
               f.location_id, fi.order_item_id, oi.product_id
        FROM sales.returns_items ri
        JOIN sales.fulfillments_items fi ON fi.fulfillment_item_id = ri.fulfillment_item_id
        JOIN sales.fulfillments f ON f.fulfillment_id = fi.fulfillment_id
        JOIN sales.sales_order_items oi ON oi.order_item_id = fi.order_item_id
        JOIN sales.invoices_items ii ON ii.fulfillment_item_id = fi.fulfillment_item_id
        WHERE ri.return_id = p_return_id
        ORDER BY ri.return_item_id
    LOOP
        UPDATE sales.returns_items
        SET return_value_vnd = LEAST(
            GREATEST(
                v_item.total_amount_vnd
                - COALESCE((
                    SELECT sum(pri.return_value_vnd)
                    FROM sales.returns_items pri
                    JOIN sales.returns psr ON psr.return_id = pri.return_id
                    WHERE pri.fulfillment_item_id = v_item.fulfillment_item_id
                      AND psr.return_status = 'COMPLETED'
                ), 0),
                0
            ),
            round(v_item.total_amount_vnd * v_item.quantity / v_item.invoiced_quantity, 0)::BIGINT
        )
        WHERE return_item_id = v_item.return_item_id;

        IF v_item.restock_quantity > 0 THEN
            INSERT INTO sales.inventory_balances(product_id, location_id)
            VALUES (v_item.product_id, v_item.location_id)
            ON CONFLICT (product_id, location_id) DO NOTHING;

            PERFORM 1 FROM sales.inventory_balances
            WHERE product_id = v_item.product_id AND location_id = v_item.location_id
            FOR UPDATE;

            UPDATE sales.inventory_balances
            SET on_hand_qty = on_hand_qty + v_item.restock_quantity,
                updated_at = CURRENT_TIMESTAMP
            WHERE product_id = v_item.product_id AND location_id = v_item.location_id;

            INSERT INTO sales.inventory_movements (
                product_id, location_id, quantity_delta, movement_type,
                source_type, source_id, created_by
            ) VALUES (
                v_item.product_id, v_item.location_id, v_item.restock_quantity,
                'RETURN_RESTOCK', 'RETURN', p_return_id, p_actor
            );
        END IF;
    END LOOP;

    SELECT COALESCE(sum(return_value_vnd), 0)::BIGINT INTO v_return_value
    FROM sales.returns_items WHERE return_id = p_return_id;

    UPDATE sales.returns
    SET return_value_vnd = v_return_value,
        return_status = 'COMPLETED',
        completed_at = CURRENT_TIMESTAMP
    WHERE return_id = p_return_id;

    SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_paid
    FROM sales.payments
    WHERE order_id = v_order_id AND payment_status = 'RECEIVED';

    SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_refunds
    FROM sales.refunds
    WHERE order_id = v_order_id AND refund_status = 'PROCESSED';

    SELECT COALESCE(sum(amount_vnd), 0)::BIGINT INTO v_pending_refunds
    FROM sales.refunds
    WHERE order_id = v_order_id
      AND refund_status IN ('PENDING_METHOD', 'PENDING_PROCESSING');

    SELECT COALESCE(sum(return_value_vnd), 0)::BIGINT INTO v_prior_returns
    FROM sales.returns
    WHERE order_id = v_order_id AND return_status = 'COMPLETED';

    SELECT invoiced_total_vnd INTO v_remaining_charge
    FROM sales.sales_orders
    WHERE order_id = v_order_id;

    v_remaining_charge := GREATEST(v_remaining_charge - v_prior_returns, 0);
    v_refund_due := GREATEST(v_paid - v_refunds - v_pending_refunds - v_remaining_charge, 0);

    IF v_refund_due > 0 THEN
        v_new_refund_id := nextval(pg_get_serial_sequence('sales.refunds', 'refund_id'));
        INSERT INTO sales.refunds (
            refund_id, order_id, return_id, refund_reason, amount_vnd, source_key
        ) VALUES (
            v_new_refund_id, v_order_id, p_return_id, 'SALES_RETURN',
            v_refund_due, 'RETURN:' || p_return_id::TEXT
        );
    END IF;

    PERFORM sales.payments_refresh_status(v_order_id);
    RETURN v_new_refund_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.inventory_adjust(
    p_product_id BIGINT,
    p_location_id BIGINT,
    p_quantity_delta NUMERIC,
    p_reason TEXT,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_balance sales.inventory_balances%ROWTYPE;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'WAREHOUSE']);
    IF p_quantity_delta IS NULL OR p_quantity_delta = 0 OR btrim(COALESCE(p_reason, '')) = '' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Non-zero adjustment and reason are required';
    END IF;

    INSERT INTO sales.inventory_balances(product_id, location_id)
    VALUES (p_product_id, p_location_id)
    ON CONFLICT (product_id, location_id) DO NOTHING;

    SELECT * INTO v_balance
    FROM sales.inventory_balances
    WHERE product_id = p_product_id AND location_id = p_location_id
    FOR UPDATE;

    IF v_balance.on_hand_qty + p_quantity_delta < v_balance.reserved_qty THEN
        RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Adjustment would reduce stock below reserved quantity';
    END IF;

    UPDATE sales.inventory_balances
    SET on_hand_qty = on_hand_qty + p_quantity_delta,
        updated_at = CURRENT_TIMESTAMP
    WHERE product_id = p_product_id AND location_id = p_location_id;

    INSERT INTO sales.inventory_movements (
        product_id, location_id, quantity_delta, movement_type,
        source_type, source_id, created_by
    ) VALUES (
        p_product_id, p_location_id, p_quantity_delta, 'ADJUSTMENT',
        p_reason, txid_current(), p_actor
    );
END;
$$;

CREATE OR REPLACE FUNCTION sales.stock_transfers_dispatch(
    p_stock_transfer_id BIGINT,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_transfer sales.stock_transfers%ROWTYPE;
    v_item RECORD;
    v_balance sales.inventory_balances%ROWTYPE;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'WAREHOUSE']);

    SELECT * INTO v_transfer
    FROM sales.stock_transfers
    WHERE stock_transfer_id = p_stock_transfer_id
    FOR UPDATE;

    IF NOT FOUND OR v_transfer.transfer_status <> 'DRAFT' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Transfer is not in draft state';
    END IF;

    FOR v_item IN
        SELECT product_id, quantity
        FROM sales.stock_transfers_items
        WHERE stock_transfer_id = p_stock_transfer_id
        ORDER BY product_id
    LOOP
        SELECT * INTO v_balance
        FROM sales.inventory_balances
        WHERE product_id = v_item.product_id
          AND location_id = v_transfer.source_location_id
        FOR UPDATE;

        IF NOT FOUND OR v_balance.on_hand_qty - v_balance.reserved_qty < v_item.quantity THEN
            RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Insufficient available stock for transfer';
        END IF;

        UPDATE sales.inventory_balances
        SET on_hand_qty = on_hand_qty - v_item.quantity,
            updated_at = CURRENT_TIMESTAMP
        WHERE product_id = v_item.product_id
          AND location_id = v_transfer.source_location_id;

        INSERT INTO sales.inventory_movements (
            product_id, location_id, quantity_delta, movement_type,
            source_type, source_id, created_by
        ) VALUES (
            v_item.product_id, v_transfer.source_location_id, -v_item.quantity,
            'TRANSFER_OUT', 'STOCK_TRANSFER', p_stock_transfer_id, p_actor
        );
    END LOOP;

    UPDATE sales.stock_transfers
    SET transfer_status = 'DISPATCHED',
        dispatched_by = p_actor,
        dispatched_at = CURRENT_TIMESTAMP
    WHERE stock_transfer_id = p_stock_transfer_id;
END;
$$;

CREATE OR REPLACE FUNCTION sales.stock_transfers_receive(
    p_stock_transfer_id BIGINT,
    p_actor BIGINT
) RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_transfer sales.stock_transfers%ROWTYPE;
    v_item RECORD;
BEGIN
    PERFORM sales.auth_require_role(p_actor, ARRAY['ADMIN', 'MANAGER', 'WAREHOUSE']);

    SELECT * INTO v_transfer
    FROM sales.stock_transfers
    WHERE stock_transfer_id = p_stock_transfer_id
    FOR UPDATE;

    IF NOT FOUND OR v_transfer.transfer_status <> 'DISPATCHED' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Only dispatched transfer can be received';
    END IF;

    FOR v_item IN
        SELECT product_id, quantity
        FROM sales.stock_transfers_items
        WHERE stock_transfer_id = p_stock_transfer_id
        ORDER BY product_id
    LOOP
        INSERT INTO sales.inventory_balances(product_id, location_id)
        VALUES (v_item.product_id, v_transfer.destination_location_id)
        ON CONFLICT (product_id, location_id) DO NOTHING;

        PERFORM 1 FROM sales.inventory_balances
        WHERE product_id = v_item.product_id
          AND location_id = v_transfer.destination_location_id
        FOR UPDATE;

        UPDATE sales.inventory_balances
        SET on_hand_qty = on_hand_qty + v_item.quantity,
            updated_at = CURRENT_TIMESTAMP
        WHERE product_id = v_item.product_id
          AND location_id = v_transfer.destination_location_id;

        INSERT INTO sales.inventory_movements (
            product_id, location_id, quantity_delta, movement_type,
            source_type, source_id, created_by
        ) VALUES (
            v_item.product_id, v_transfer.destination_location_id, v_item.quantity,
            'TRANSFER_IN', 'STOCK_TRANSFER', p_stock_transfer_id, p_actor
        );
    END LOOP;

    UPDATE sales.stock_transfers
    SET transfer_status = 'RECEIVED',
        received_by = p_actor,
        received_at = CURRENT_TIMESTAMP
    WHERE stock_transfer_id = p_stock_transfer_id;
END;
$$;

-- CRUD của từng bảng được khai báo riêng để dễ đọc, kiểm tra cột và lần theo lỗi.
-- get_by_id/delete nhận object khóa chính; save giữ nguyên cột không được gửi khi cập nhật.
-- auth_users chỉ trả các cột an toàn, không bao gồm password_hash.
DROP FUNCTION IF EXISTS sales.auth_users_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.auth_users_delete(JSONB);
DROP FUNCTION IF EXISTS sales.auth_roles_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.auth_roles_delete(JSONB);
DROP FUNCTION IF EXISTS sales.customers_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.customers_delete(JSONB);
DROP FUNCTION IF EXISTS sales.customers_addresses_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.customers_addresses_delete(JSONB);
DROP FUNCTION IF EXISTS sales.locations_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.locations_delete(JSONB);
DROP FUNCTION IF EXISTS sales.products_categories_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.products_categories_delete(JSONB);
DROP FUNCTION IF EXISTS sales.products_tax_categories_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.products_tax_categories_delete(JSONB);
DROP FUNCTION IF EXISTS sales.products_tax_rates_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.products_tax_rates_delete(JSONB);
DROP FUNCTION IF EXISTS sales.products_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.products_delete(JSONB);
DROP FUNCTION IF EXISTS sales.promotions_get_by_id(JSONB);
DROP FUNCTION IF EXISTS sales.promotions_delete(JSONB);

CREATE OR REPLACE FUNCTION sales.auth_users_get_all()
RETURNS TABLE (user_id BIGINT, email TEXT, display_name TEXT, is_active BOOLEAN, created_at TIMESTAMPTZ)
LANGUAGE sql STABLE
AS $$
    SELECT source.user_id, source.email, source.display_name, source.is_active, source.created_at
    FROM sales.auth_users AS source
$$;

CREATE OR REPLACE FUNCTION sales.auth_users_get_by_id(p_key JSONB)
RETURNS TABLE (user_id BIGINT, email TEXT, display_name TEXT, is_active BOOLEAN, created_at TIMESTAMPTZ)
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính user_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'user_id')
       OR p_key -> 'user_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính user_id.';
    END IF;

    v_id := (p_key->>'user_id')::BIGINT;
    RETURN QUERY
    SELECT source.user_id, source.email, source.display_name, source.is_active, source.created_at
    FROM sales.auth_users AS source
    WHERE source.user_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.auth_users_save(p_data JSONB)
RETURNS TABLE (user_id BIGINT, email TEXT, display_name TEXT, is_active BOOLEAN, created_at TIMESTAMPTZ)
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.auth_users%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF p_data ? 'password' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Chỉ được lưu password_hash đã băm; không gửi mật khẩu thô.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['user_id', 'email', 'password_hash', 'display_name', 'is_active']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'user_id' AND p_data -> 'user_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'user_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.auth_users
        WHERE user_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'user_id' <> '{}'::JSONB THEN
            UPDATE sales.auth_users AS target
            SET
                email = CASE WHEN p_data ? 'email' THEN v_row.email ELSE target.email END,
                password_hash = CASE WHEN p_data ? 'password_hash' THEN v_row.password_hash ELSE target.password_hash END,
                display_name = CASE WHEN p_data ? 'display_name' THEN v_row.display_name ELSE target.display_name END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END
            WHERE target.user_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        IF NOT (p_data ? 'password_hash') THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Khi tạo tài khoản phải gửi password_hash đã băm.';
        END IF;
        v_row := jsonb_populate_record(NULL::sales.auth_users, p_data);
        INSERT INTO sales.auth_users (email, password_hash, display_name, is_active)
        VALUES (v_row.email, v_row.password_hash, v_row.display_name, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN QUERY SELECT v_row.user_id, v_row.email, v_row.display_name, v_row.is_active, v_row.created_at;
END;
$$;

CREATE OR REPLACE FUNCTION sales.auth_users_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính user_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'user_id')
       OR p_key -> 'user_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính user_id.';
    END IF;

    v_id := (p_key->>'user_id')::BIGINT;
    DELETE FROM sales.auth_users
    WHERE user_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.auth_roles_get_all()
RETURNS SETOF sales.auth_roles
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.auth_roles
$$;

CREATE OR REPLACE FUNCTION sales.auth_roles_get_by_id(p_key JSONB)
RETURNS SETOF sales.auth_roles
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính role_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'role_id')
       OR p_key -> 'role_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính role_id.';
    END IF;

    v_id := (p_key->>'role_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.auth_roles AS source
    WHERE source.role_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.auth_roles_save(p_data JSONB)
RETURNS SETOF sales.auth_roles
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.auth_roles%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['role_id', 'role_code', 'role_name']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'role_id' AND p_data -> 'role_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'role_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.auth_roles
        WHERE role_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'role_id' <> '{}'::JSONB THEN
            UPDATE sales.auth_roles AS target
            SET
                role_code = CASE WHEN p_data ? 'role_code' THEN v_row.role_code ELSE target.role_code END,
                role_name = CASE WHEN p_data ? 'role_name' THEN v_row.role_name ELSE target.role_name END
            WHERE target.role_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.auth_roles, p_data);
        INSERT INTO sales.auth_roles (role_code, role_name)
        VALUES (v_row.role_code, v_row.role_name)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.auth_roles_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính role_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'role_id')
       OR p_key -> 'role_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính role_id.';
    END IF;

    v_id := (p_key->>'role_id')::BIGINT;
    DELETE FROM sales.auth_roles
    WHERE role_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.customers_get_all()
RETURNS SETOF sales.customers
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.customers
$$;

CREATE OR REPLACE FUNCTION sales.customers_get_by_id(p_key JSONB)
RETURNS SETOF sales.customers
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính customer_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'customer_id')
       OR p_key -> 'customer_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính customer_id.';
    END IF;

    v_id := (p_key->>'customer_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.customers AS source
    WHERE source.customer_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.customers_save(p_data JSONB)
RETURNS SETOF sales.customers
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.customers%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['customer_id', 'user_id', 'full_name', 'email', 'phone', 'is_active']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'customer_id' AND p_data -> 'customer_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'customer_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.customers
        WHERE customer_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'customer_id' <> '{}'::JSONB THEN
            UPDATE sales.customers AS target
            SET
                user_id = CASE WHEN p_data ? 'user_id' THEN v_row.user_id ELSE target.user_id END,
                full_name = CASE WHEN p_data ? 'full_name' THEN v_row.full_name ELSE target.full_name END,
                email = CASE WHEN p_data ? 'email' THEN v_row.email ELSE target.email END,
                phone = CASE WHEN p_data ? 'phone' THEN v_row.phone ELSE target.phone END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END
            WHERE target.customer_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.customers, p_data);
        INSERT INTO sales.customers (user_id, full_name, email, phone, is_active)
        VALUES (v_row.user_id, v_row.full_name, v_row.email, v_row.phone, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.customers_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính customer_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'customer_id')
       OR p_key -> 'customer_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính customer_id.';
    END IF;

    v_id := (p_key->>'customer_id')::BIGINT;
    DELETE FROM sales.customers
    WHERE customer_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.customers_addresses_get_all()
RETURNS SETOF sales.customers_addresses
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.customers_addresses
$$;

CREATE OR REPLACE FUNCTION sales.customers_addresses_get_by_id(p_key JSONB)
RETURNS SETOF sales.customers_addresses
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính address_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'address_id')
       OR p_key -> 'address_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính address_id.';
    END IF;

    v_id := (p_key->>'address_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.customers_addresses AS source
    WHERE source.address_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.customers_addresses_save(p_data JSONB)
RETURNS SETOF sales.customers_addresses
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.customers_addresses%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['address_id', 'customer_id', 'recipient_name', 'phone', 'address_line', 'ward', 'district', 'province', 'is_default']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'address_id' AND p_data -> 'address_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'address_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.customers_addresses
        WHERE address_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'address_id' <> '{}'::JSONB THEN
            UPDATE sales.customers_addresses AS target
            SET
                customer_id = CASE WHEN p_data ? 'customer_id' THEN v_row.customer_id ELSE target.customer_id END,
                recipient_name = CASE WHEN p_data ? 'recipient_name' THEN v_row.recipient_name ELSE target.recipient_name END,
                phone = CASE WHEN p_data ? 'phone' THEN v_row.phone ELSE target.phone END,
                address_line = CASE WHEN p_data ? 'address_line' THEN v_row.address_line ELSE target.address_line END,
                ward = CASE WHEN p_data ? 'ward' THEN v_row.ward ELSE target.ward END,
                district = CASE WHEN p_data ? 'district' THEN v_row.district ELSE target.district END,
                province = CASE WHEN p_data ? 'province' THEN v_row.province ELSE target.province END,
                is_default = CASE WHEN p_data ? 'is_default' THEN v_row.is_default ELSE target.is_default END
            WHERE target.address_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.customers_addresses, p_data);
        INSERT INTO sales.customers_addresses (customer_id, recipient_name, phone, address_line, ward, district, province, is_default)
        VALUES (v_row.customer_id, v_row.recipient_name, v_row.phone, v_row.address_line, v_row.ward, v_row.district, v_row.province, CASE WHEN p_data ? 'is_default' THEN v_row.is_default ELSE FALSE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.customers_addresses_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính address_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'address_id')
       OR p_key -> 'address_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính address_id.';
    END IF;

    v_id := (p_key->>'address_id')::BIGINT;
    DELETE FROM sales.customers_addresses
    WHERE address_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.locations_get_all()
RETURNS SETOF sales.locations
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.locations
$$;

CREATE OR REPLACE FUNCTION sales.locations_get_by_id(p_key JSONB)
RETURNS SETOF sales.locations
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính location_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'location_id')
       OR p_key -> 'location_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính location_id.';
    END IF;

    v_id := (p_key->>'location_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.locations AS source
    WHERE source.location_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.locations_save(p_data JSONB)
RETURNS SETOF sales.locations
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.locations%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['location_id', 'location_code', 'location_name', 'location_type', 'address_line', 'province', 'can_hold_stock', 'allocation_priority', 'is_active']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'location_id' AND p_data -> 'location_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'location_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.locations
        WHERE location_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'location_id' <> '{}'::JSONB THEN
            UPDATE sales.locations AS target
            SET
                location_code = CASE WHEN p_data ? 'location_code' THEN v_row.location_code ELSE target.location_code END,
                location_name = CASE WHEN p_data ? 'location_name' THEN v_row.location_name ELSE target.location_name END,
                location_type = CASE WHEN p_data ? 'location_type' THEN v_row.location_type ELSE target.location_type END,
                address_line = CASE WHEN p_data ? 'address_line' THEN v_row.address_line ELSE target.address_line END,
                province = CASE WHEN p_data ? 'province' THEN v_row.province ELSE target.province END,
                can_hold_stock = CASE WHEN p_data ? 'can_hold_stock' THEN v_row.can_hold_stock ELSE target.can_hold_stock END,
                allocation_priority = CASE WHEN p_data ? 'allocation_priority' THEN v_row.allocation_priority ELSE target.allocation_priority END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END
            WHERE target.location_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.locations, p_data);
        INSERT INTO sales.locations (location_code, location_name, location_type, address_line, province, can_hold_stock, allocation_priority, is_active)
        VALUES (v_row.location_code, v_row.location_name, v_row.location_type, v_row.address_line, v_row.province, CASE WHEN p_data ? 'can_hold_stock' THEN v_row.can_hold_stock ELSE TRUE END, CASE WHEN p_data ? 'allocation_priority' THEN v_row.allocation_priority ELSE 100 END, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.locations_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính location_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'location_id')
       OR p_key -> 'location_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính location_id.';
    END IF;

    v_id := (p_key->>'location_id')::BIGINT;
    DELETE FROM sales.locations
    WHERE location_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_categories_get_all()
RETURNS SETOF sales.products_categories
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.products_categories
$$;

CREATE OR REPLACE FUNCTION sales.products_categories_get_by_id(p_key JSONB)
RETURNS SETOF sales.products_categories
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính category_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'category_id')
       OR p_key -> 'category_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính category_id.';
    END IF;

    v_id := (p_key->>'category_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.products_categories AS source
    WHERE source.category_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_categories_save(p_data JSONB)
RETURNS SETOF sales.products_categories
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.products_categories%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['category_id', 'parent_id', 'category_code', 'category_name', 'is_active']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'category_id' AND p_data -> 'category_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'category_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.products_categories
        WHERE category_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'category_id' <> '{}'::JSONB THEN
            UPDATE sales.products_categories AS target
            SET
                parent_id = CASE WHEN p_data ? 'parent_id' THEN v_row.parent_id ELSE target.parent_id END,
                category_code = CASE WHEN p_data ? 'category_code' THEN v_row.category_code ELSE target.category_code END,
                category_name = CASE WHEN p_data ? 'category_name' THEN v_row.category_name ELSE target.category_name END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END
            WHERE target.category_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.products_categories, p_data);
        INSERT INTO sales.products_categories (parent_id, category_code, category_name, is_active)
        VALUES (v_row.parent_id, v_row.category_code, v_row.category_name, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_categories_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính category_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'category_id')
       OR p_key -> 'category_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính category_id.';
    END IF;

    v_id := (p_key->>'category_id')::BIGINT;
    DELETE FROM sales.products_categories
    WHERE category_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_categories_get_all()
RETURNS SETOF sales.products_tax_categories
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.products_tax_categories
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_categories_get_by_id(p_key JSONB)
RETURNS SETOF sales.products_tax_categories
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_category_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'tax_category_id')
       OR p_key -> 'tax_category_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_category_id.';
    END IF;

    v_id := (p_key->>'tax_category_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.products_tax_categories AS source
    WHERE source.tax_category_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_categories_save(p_data JSONB)
RETURNS SETOF sales.products_tax_categories
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.products_tax_categories%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['tax_category_id', 'tax_code', 'tax_name', 'is_active']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'tax_category_id' AND p_data -> 'tax_category_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'tax_category_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.products_tax_categories
        WHERE tax_category_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'tax_category_id' <> '{}'::JSONB THEN
            UPDATE sales.products_tax_categories AS target
            SET
                tax_code = CASE WHEN p_data ? 'tax_code' THEN v_row.tax_code ELSE target.tax_code END,
                tax_name = CASE WHEN p_data ? 'tax_name' THEN v_row.tax_name ELSE target.tax_name END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END
            WHERE target.tax_category_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.products_tax_categories, p_data);
        INSERT INTO sales.products_tax_categories (tax_code, tax_name, is_active)
        VALUES (v_row.tax_code, v_row.tax_name, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_categories_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_category_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'tax_category_id')
       OR p_key -> 'tax_category_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_category_id.';
    END IF;

    v_id := (p_key->>'tax_category_id')::BIGINT;
    DELETE FROM sales.products_tax_categories
    WHERE tax_category_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_rates_get_all()
RETURNS SETOF sales.products_tax_rates
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.products_tax_rates
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_rates_get_by_id(p_key JSONB)
RETURNS SETOF sales.products_tax_rates
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_rate_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'tax_rate_id')
       OR p_key -> 'tax_rate_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_rate_id.';
    END IF;

    v_id := (p_key->>'tax_rate_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.products_tax_rates AS source
    WHERE source.tax_rate_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_rates_save(p_data JSONB)
RETURNS SETOF sales.products_tax_rates
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.products_tax_rates%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['tax_rate_id', 'tax_category_id', 'rate_percent', 'valid_from', 'valid_to', 'created_by']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'tax_rate_id' AND p_data -> 'tax_rate_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'tax_rate_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.products_tax_rates
        WHERE tax_rate_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'tax_rate_id' <> '{}'::JSONB THEN
            UPDATE sales.products_tax_rates AS target
            SET
                tax_category_id = CASE WHEN p_data ? 'tax_category_id' THEN v_row.tax_category_id ELSE target.tax_category_id END,
                rate_percent = CASE WHEN p_data ? 'rate_percent' THEN v_row.rate_percent ELSE target.rate_percent END,
                valid_from = CASE WHEN p_data ? 'valid_from' THEN v_row.valid_from ELSE target.valid_from END,
                valid_to = CASE WHEN p_data ? 'valid_to' THEN v_row.valid_to ELSE target.valid_to END,
                created_by = CASE WHEN p_data ? 'created_by' THEN v_row.created_by ELSE target.created_by END
            WHERE target.tax_rate_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.products_tax_rates, p_data);
        INSERT INTO sales.products_tax_rates (tax_category_id, rate_percent, valid_from, valid_to, created_by)
        VALUES (v_row.tax_category_id, v_row.rate_percent, v_row.valid_from, v_row.valid_to, v_row.created_by)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_tax_rates_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_rate_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'tax_rate_id')
       OR p_key -> 'tax_rate_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính tax_rate_id.';
    END IF;

    v_id := (p_key->>'tax_rate_id')::BIGINT;
    DELETE FROM sales.products_tax_rates
    WHERE tax_rate_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_get_all()
RETURNS SETOF sales.products
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.products
$$;

CREATE OR REPLACE FUNCTION sales.products_get_by_id(p_key JSONB)
RETURNS SETOF sales.products
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính product_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'product_id')
       OR p_key -> 'product_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính product_id.';
    END IF;

    v_id := (p_key->>'product_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.products AS source
    WHERE source.product_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_save(p_data JSONB)
RETURNS SETOF sales.products
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.products%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['product_id', 'category_id', 'tax_category_id', 'sku', 'product_name', 'unit_code', 'is_active']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'product_id' AND p_data -> 'product_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'product_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.products
        WHERE product_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'product_id' <> '{}'::JSONB THEN
            UPDATE sales.products AS target
            SET
                category_id = CASE WHEN p_data ? 'category_id' THEN v_row.category_id ELSE target.category_id END,
                tax_category_id = CASE WHEN p_data ? 'tax_category_id' THEN v_row.tax_category_id ELSE target.tax_category_id END,
                sku = CASE WHEN p_data ? 'sku' THEN v_row.sku ELSE target.sku END,
                product_name = CASE WHEN p_data ? 'product_name' THEN v_row.product_name ELSE target.product_name END,
                unit_code = CASE WHEN p_data ? 'unit_code' THEN v_row.unit_code ELSE target.unit_code END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END
            WHERE target.product_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.products, p_data);
        INSERT INTO sales.products (category_id, tax_category_id, sku, product_name, unit_code, is_active)
        VALUES (v_row.category_id, v_row.tax_category_id, v_row.sku, v_row.product_name, v_row.unit_code, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.products_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính product_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'product_id')
       OR p_key -> 'product_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính product_id.';
    END IF;

    v_id := (p_key->>'product_id')::BIGINT;
    DELETE FROM sales.products
    WHERE product_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION sales.promotions_get_all()
RETURNS SETOF sales.promotions
LANGUAGE sql STABLE
AS $$
    SELECT *
    FROM sales.promotions
$$;

CREATE OR REPLACE FUNCTION sales.promotions_get_by_id(p_key JSONB)
RETURNS SETOF sales.promotions
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính promotion_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'promotion_id')
       OR p_key -> 'promotion_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính promotion_id.';
    END IF;

    v_id := (p_key->>'promotion_id')::BIGINT;
    RETURN QUERY
    SELECT source.*
    FROM sales.promotions AS source
    WHERE source.promotion_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION sales.promotions_save(p_data JSONB)
RETURNS SETOF sales.promotions
LANGUAGE plpgsql
AS $$
DECLARE
    v_row sales.promotions%ROWTYPE;
    v_id BIGINT;
BEGIN
    IF p_data IS NULL OR jsonb_typeof(p_data) IS DISTINCT FROM 'object'
       OR p_data = '{}'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Dữ liệu phải là một object JSON không rỗng.';
    END IF;

    IF p_data ? 'created_at' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Trường created_at do cơ sở dữ liệu quản lý.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_data) AS supplied(key)
        WHERE NOT (supplied.key = ANY (ARRAY['promotion_id', 'promotion_code', 'promotion_name', 'valid_from', 'valid_to', 'is_active', 'created_by']::TEXT[]))
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Request chứa trường không được hỗ trợ.';
    END IF;

    IF p_data ? 'promotion_id' AND p_data -> 'promotion_id' <> 'null'::JSONB THEN
        v_id := (p_data->>'promotion_id')::BIGINT;
        SELECT * INTO v_row
        FROM sales.promotions
        WHERE promotion_id = v_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
        END IF;

        v_row := jsonb_populate_record(v_row, p_data);
        IF p_data - 'promotion_id' <> '{}'::JSONB THEN
            UPDATE sales.promotions AS target
            SET
                promotion_code = CASE WHEN p_data ? 'promotion_code' THEN v_row.promotion_code ELSE target.promotion_code END,
                promotion_name = CASE WHEN p_data ? 'promotion_name' THEN v_row.promotion_name ELSE target.promotion_name END,
                valid_from = CASE WHEN p_data ? 'valid_from' THEN v_row.valid_from ELSE target.valid_from END,
                valid_to = CASE WHEN p_data ? 'valid_to' THEN v_row.valid_to ELSE target.valid_to END,
                is_active = CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE target.is_active END,
                created_by = CASE WHEN p_data ? 'created_by' THEN v_row.created_by ELSE target.created_by END
            WHERE target.promotion_id = v_id
            RETURNING target.* INTO v_row;
        END IF;
    ELSE
        v_row := jsonb_populate_record(NULL::sales.promotions, p_data);
        INSERT INTO sales.promotions (promotion_code, promotion_name, valid_from, valid_to, is_active, created_by)
        VALUES (v_row.promotion_code, v_row.promotion_name, v_row.valid_from, v_row.valid_to, CASE WHEN p_data ? 'is_active' THEN v_row.is_active ELSE TRUE END, v_row.created_by)
        RETURNING * INTO v_row;
    END IF;

    RETURN NEXT v_row;
END;
$$;

CREATE OR REPLACE FUNCTION sales.promotions_delete(p_key JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_key IS NULL OR jsonb_typeof(p_key) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính promotion_id.';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_key)) <> 1
       OR NOT (p_key ? 'promotion_id')
       OR p_key -> 'promotion_id' = 'null'::JSONB THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Phải gửi duy nhất khóa chính promotion_id.';
    END IF;

    v_id := (p_key->>'promotion_id')::BIGINT;
    DELETE FROM sales.promotions
    WHERE promotion_id = v_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001', MESSAGE = 'Không tìm thấy bản ghi.';
    END IF;

    RETURN TRUE;
END;
$$;

-- Dọn các helper tổng quát cũ khỏi database đã cài phiên bản trước.
DROP FUNCTION IF EXISTS sales._master_data_get_by_id(TEXT, JSONB);
DROP FUNCTION IF EXISTS sales._master_data_save(TEXT, JSONB);
DROP FUNCTION IF EXISTS sales._master_data_delete(TEXT, JSONB);

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA sales FROM PUBLIC;

CREATE OR REPLACE PROCEDURE sales.sales_process_command(
    p_cmd TEXT,
    p_json_input JSONB,
    p_actor_id BIGINT,
    INOUT p_cursor REFCURSOR
)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_cursor IS NULL OR btrim(p_cursor::text) = '' THEN
        p_cursor := 'sales_command_cursor';
    END IF;

    IF p_cmd = 'auth_users_get_all' OR p_cmd = 'auth_users_get_by_id' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN']);
        IF p_cmd = 'auth_users_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.auth_users_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.auth_users_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'auth_users_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN']);
        OPEN p_cursor FOR SELECT * FROM sales.auth_users_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'auth_users_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN']);
        OPEN p_cursor FOR SELECT sales.auth_users_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'auth_roles_get_all' OR p_cmd = 'auth_roles_get_by_id' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN']);
        IF p_cmd = 'auth_roles_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.auth_roles_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.auth_roles_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'auth_roles_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN']);
        OPEN p_cursor FOR SELECT * FROM sales.auth_roles_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'auth_roles_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN']);
        OPEN p_cursor FOR SELECT sales.auth_roles_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'customers_get_all' OR p_cmd = 'customers_get_by_id' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        IF p_cmd = 'customers_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.customers_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.customers_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'customers_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.customers_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'customers_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.customers_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'customers_addresses_get_all' OR p_cmd = 'customers_addresses_get_by_id' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        IF p_cmd = 'customers_addresses_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.customers_addresses_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.customers_addresses_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'customers_addresses_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.customers_addresses_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'customers_addresses_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.customers_addresses_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'locations_get_all' OR p_cmd = 'locations_get_by_id' THEN
        NULL;
        IF p_cmd = 'locations_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.locations_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.locations_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'locations_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.locations_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'locations_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.locations_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'products_categories_get_all' OR p_cmd = 'products_categories_get_by_id' THEN
        NULL;
        IF p_cmd = 'products_categories_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.products_categories_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.products_categories_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'products_categories_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.products_categories_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'products_categories_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.products_categories_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'products_tax_categories_get_all' OR p_cmd = 'products_tax_categories_get_by_id' THEN
        NULL;
        IF p_cmd = 'products_tax_categories_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.products_tax_categories_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.products_tax_categories_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'products_tax_categories_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.products_tax_categories_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'products_tax_categories_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.products_tax_categories_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'products_tax_rates_get_all' OR p_cmd = 'products_tax_rates_get_by_id' THEN
        NULL;
        IF p_cmd = 'products_tax_rates_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.products_tax_rates_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.products_tax_rates_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'products_tax_rates_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.products_tax_rates_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'products_tax_rates_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.products_tax_rates_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'products_get_all' OR p_cmd = 'products_get_by_id' THEN
        NULL;
        IF p_cmd = 'products_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.products_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.products_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'products_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.products_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'products_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.products_delete(p_json_input) AS success;
        RETURN;
    END IF;

    IF p_cmd = 'promotions_get_all' OR p_cmd = 'promotions_get_by_id' THEN
        NULL;
        IF p_cmd = 'promotions_get_all' THEN
            OPEN p_cursor FOR SELECT * FROM sales.promotions_get_all();
        ELSE
            OPEN p_cursor FOR SELECT * FROM sales.promotions_get_by_id(p_json_input);
        END IF;
        RETURN;
    ELSIF p_cmd = 'promotions_save' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT * FROM sales.promotions_save(p_json_input);
        RETURN;
    ELSIF p_cmd = 'promotions_delete' THEN
        PERFORM sales.auth_require_role(p_actor_id, ARRAY['ADMIN', 'MANAGER']);
        OPEN p_cursor FOR SELECT sales.promotions_delete(p_json_input) AS success;
        RETURN;
    END IF;

    CASE p_cmd
        WHEN 'product_price__propose' THEN
            OPEN p_cursor FOR
            SELECT sales.products_propose_price(
                (p_json_input->>'product_id')::BIGINT,
                (p_json_input->>'unit_price_vnd')::BIGINT,
                (p_json_input->>'valid_from')::TIMESTAMPTZ,
                p_actor_id
            ) AS product_price_id;

        WHEN 'product_price__approve' THEN
            PERFORM sales.products_approve_price(
                (p_json_input->>'product_price_id')::BIGINT,
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'product_price_id')::BIGINT AS product_price_id,
                   TRUE AS success;

        WHEN 'sales_order__open' THEN
            OPEN p_cursor FOR
            SELECT *
            FROM sales.sales_open_order(
                p_json_input->>'channel',
                NULLIF(p_json_input->>'customer_id', '')::BIGINT,
                p_actor_id,
                p_json_input->'items',
                p_json_input->'shipping_address',
                p_json_input->>'customer_note'
            );

        WHEN 'sales_order__confirm' THEN
            OPEN p_cursor FOR
            SELECT *
            FROM sales.sales_confirm_order(
                (p_json_input->>'order_id')::BIGINT,
                p_actor_id
            );

        WHEN 'sales_order__cancel' THEN
            PERFORM sales.sales_cancel_order(
                (p_json_input->>'order_id')::BIGINT,
                p_actor_id,
                p_json_input->>'reason'
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'order_id')::BIGINT AS order_id,
                   'CANCELLED'::TEXT AS order_status,
                   TRUE AS success;

        WHEN 'payment__record' THEN
            OPEN p_cursor FOR
            SELECT *
            FROM sales.payments_record(
                (p_json_input->>'order_id')::BIGINT,
                p_json_input->>'method',
                (p_json_input->>'amount_vnd')::BIGINT,
                p_json_input->>'idempotency_key',
                p_json_input->>'external_reference',
                p_actor_id
            );

        WHEN 'fulfillment__dispatch' THEN
            OPEN p_cursor FOR
            SELECT sales.fulfillments_dispatch(
                (p_json_input->>'order_id')::BIGINT,
                (p_json_input->>'location_id')::BIGINT,
                p_json_input->>'fulfillment_type',
                p_json_input->'items',
                p_actor_id,
                p_json_input->>'tracking_number'
            ) AS fulfillment_id;

        WHEN 'fulfillment__mark_delivered' THEN
            PERFORM sales.fulfillments_mark_delivered(
                (p_json_input->>'fulfillment_id')::BIGINT,
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'fulfillment_id')::BIGINT AS fulfillment_id,
                   'DELIVERED'::TEXT AS fulfillment_status,
                   TRUE AS success;

        WHEN 'invoice__issue' THEN
            OPEN p_cursor FOR
            SELECT sales.invoices_issue(
                (p_json_input->>'fulfillment_id')::BIGINT,
                p_actor_id
            ) AS invoice_id;

        WHEN 'sales_report__weekly' THEN
            OPEN p_cursor FOR
            SELECT *
            FROM sales.reports_weekly_sales(
                (p_json_input->>'week_start')::DATE,
                p_actor_id
            );

        WHEN 'refund__request_overpayment' THEN
            OPEN p_cursor FOR
            SELECT sales.refunds_request_overpayment(
                (p_json_input->>'order_id')::BIGINT,
                (p_json_input->>'amount_vnd')::BIGINT,
                p_json_input->>'idempotency_key',
                p_actor_id
            ) AS refund_id;

        WHEN 'refund__process_method' THEN
            PERFORM sales.refunds_process_method(
                (p_json_input->>'refund_id')::BIGINT,
                p_json_input->>'method',
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'refund_id')::BIGINT AS refund_id,
                   'PENDING_PROCESSING'::TEXT AS refund_status,
                   TRUE AS success;

        WHEN 'refund__complete' THEN
            PERFORM sales.refunds_complete(
                (p_json_input->>'refund_id')::BIGINT,
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'refund_id')::BIGINT AS refund_id,
                   'PROCESSED'::TEXT AS refund_status,
                   TRUE AS success;

        WHEN 'sales_return__request' THEN
            OPEN p_cursor FOR
            SELECT sales.returns_request(
                (p_json_input->>'order_id')::BIGINT,
                p_json_input->'items',
                p_json_input->>'reason',
                p_actor_id
            ) AS return_id;

        WHEN 'sales_return__approve' THEN
            PERFORM sales.returns_approve(
                (p_json_input->>'return_id')::BIGINT,
                (p_json_input->>'approved')::BOOLEAN,
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'return_id')::BIGINT AS return_id,
                   CASE WHEN (p_json_input->>'approved')::BOOLEAN
                        THEN 'APPROVED'::TEXT
                        ELSE 'REJECTED'::TEXT END AS return_status,
                   TRUE AS success;

        WHEN 'sales_return__inspect' THEN
            PERFORM sales.returns_inspect(
                (p_json_input->>'return_id')::BIGINT,
                p_json_input->'inspection',
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'return_id')::BIGINT AS return_id,
                   'INSPECTED'::TEXT AS return_status,
                   TRUE AS success;

        WHEN 'sales_return__complete' THEN
            OPEN p_cursor FOR
            SELECT sales.returns_complete(
                (p_json_input->>'return_id')::BIGINT,
                p_actor_id
            ) AS refund_id;

        WHEN 'inventory__adjust' THEN
            PERFORM sales.inventory_adjust(
                (p_json_input->>'product_id')::BIGINT,
                (p_json_input->>'location_id')::BIGINT,
                (p_json_input->>'quantity_delta')::NUMERIC,
                p_json_input->>'reason',
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'product_id')::BIGINT AS product_id,
                   (p_json_input->>'location_id')::BIGINT AS location_id,
                   TRUE AS success;

        WHEN 'stock_transfer__dispatch' THEN
            PERFORM sales.stock_transfers_dispatch(
                (p_json_input->>'stock_transfer_id')::BIGINT,
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'stock_transfer_id')::BIGINT AS stock_transfer_id,
                   'DISPATCHED'::TEXT AS transfer_status,
                   TRUE AS success;

        WHEN 'stock_transfer__receive' THEN
            PERFORM sales.stock_transfers_receive(
                (p_json_input->>'stock_transfer_id')::BIGINT,
                p_actor_id
            );
            OPEN p_cursor FOR
            SELECT (p_json_input->>'stock_transfer_id')::BIGINT AS stock_transfer_id,
                   'RECEIVED'::TEXT AS transfer_status,
                   TRUE AS success;

        ELSE
            RAISE EXCEPTION USING
                ERRCODE = 'P1001',
                MESSAGE = 'Unknown Sales Management command';
    END CASE;
END;
$$;

REVOKE EXECUTE ON PROCEDURE sales.sales_process_command(TEXT, JSONB, BIGINT, REFCURSOR) FROM PUBLIC;
