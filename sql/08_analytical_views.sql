 VIEW 1 : MONTHLY SALES PERFORMANCE


CREATE OR REPLACE VIEW vw_sales_monthly AS

WITH order_values AS (
    SELECT
        order_id,
        SUM(price) AS product_revenue,
        SUM(freight_value) AS freight_revenue
    FROM order_items
    GROUP BY order_id
)

SELECT
    DATE_TRUNC('month', o.order_purchase_timestamp)::date AS sales_month,

    COUNT(DISTINCT o.order_id) AS total_orders,

    COUNT(DISTINCT o.order_id)
        FILTER (WHERE o.order_status = 'delivered') AS delivered_orders,

    COUNT(DISTINCT o.order_id)
        FILTER (WHERE o.order_status = 'canceled') AS canceled_orders,

    COUNT(DISTINCT c.customer_unique_id) AS unique_customers,

    COALESCE(
        SUM(ov.product_revenue)
            FILTER (WHERE o.order_status = 'delivered'),
        0
    ) AS delivered_product_revenue,

    COALESCE(
        SUM(ov.freight_revenue)
            FILTER (WHERE o.order_status = 'delivered'),
        0
    ) AS delivered_freight_revenue,

    COALESCE(
        SUM(ov.product_revenue + ov.freight_revenue)
            FILTER (WHERE o.order_status = 'delivered'),
        0
    ) AS delivered_total_revenue

FROM orders o
LEFT JOIN customers c
    ON o.customer_id = c.customer_id
LEFT JOIN order_values ov
    ON o.order_id = ov.order_id

GROUP BY DATE_TRUNC('month', o.order_purchase_timestamp);


-- ============================================================
-- VIEW 2 : PRODUCT CATEGORY PERFORMANCE
-- Grain: one row per product category
-- ============================================================

CREATE OR REPLACE VIEW vw_product_category_performance AS

SELECT
    COALESCE(
        t.product_category_name_english,
        p.product_category_name,
        'Non renseignée'
    ) AS product_category,

    COUNT(*) AS total_items,

    COUNT(DISTINCT oi.order_id) AS total_orders,

    COUNT(DISTINCT oi.product_id) AS unique_products,

    SUM(oi.price) AS product_revenue,

    SUM(oi.freight_value) AS freight_revenue,

    SUM(oi.price + oi.freight_value) AS total_revenue,

    ROUND(AVG(oi.price), 2) AS average_product_price

FROM order_items oi

JOIN orders o
    ON oi.order_id = o.order_id

JOIN products p
    ON oi.product_id = p.product_id

LEFT JOIN product_category_name_translation t
    ON p.product_category_name = t.product_category_name

WHERE o.order_status = 'delivered'

GROUP BY
    COALESCE(
        t.product_category_name_english,
        p.product_category_name,
        'Non renseignée'
    );


-- ============================================================
-- VIEW 3 : SELLER PERFORMANCE
-- Grain: one row per seller
-- ============================================================

CREATE OR REPLACE VIEW vw_seller_performance AS

SELECT
    s.seller_id,
    s.seller_city,
    s.seller_state,

    COUNT(DISTINCT oi.order_id) AS total_orders,

    COUNT(*) AS total_items,

    SUM(oi.price) AS product_revenue,

    SUM(oi.freight_value) AS freight_revenue,

    SUM(oi.price + oi.freight_value) AS total_revenue,

    ROUND(AVG(oi.price), 2) AS average_item_price

FROM order_items oi

JOIN orders o
    ON oi.order_id = o.order_id

JOIN sellers s
    ON oi.seller_id = s.seller_id

WHERE o.order_status = 'delivered'

GROUP BY
    s.seller_id,
    s.seller_city,
    s.seller_state;


-- ============================================================
-- VIEW 4 : DELIVERY PERFORMANCE
-- Grain: one row per delivered order
-- ============================================================

CREATE OR REPLACE VIEW vw_delivery_performance AS

SELECT
    o.order_id,
    o.customer_id,

    o.order_purchase_timestamp,
    o.order_delivered_carrier_date,
    o.order_delivered_customer_date,
    o.order_estimated_delivery_date,

    ROUND(
        (
            EXTRACT(
                EPOCH FROM (
                    o.order_delivered_customer_date
                    - o.order_purchase_timestamp
                )
            ) / 86400
        )::numeric,
        2
    ) AS delivery_days,

    ROUND(
        (
            EXTRACT(
                EPOCH FROM (
                    o.order_delivered_carrier_date
                    - o.order_purchase_timestamp
                )
            ) / 86400
        )::numeric,
        2
    ) AS days_to_carrier,

    ROUND(
        (
            EXTRACT(
                EPOCH FROM (
                    o.order_delivered_customer_date
                    - o.order_estimated_delivery_date
                )
            ) / 86400
        )::numeric,
        2
    ) AS delay_days,

    CASE
        WHEN o.order_delivered_customer_date IS NULL
          OR o.order_estimated_delivery_date IS NULL
            THEN NULL
        WHEN o.order_delivered_customer_date
             <= o.order_estimated_delivery_date
            THEN TRUE
        ELSE FALSE
    END AS is_on_time

FROM orders o

WHERE o.order_status = 'delivered';


-- ============================================================
-- VIEW 5 : CUSTOMER RFM ANALYSIS
-- Grain: one row per unique customer
-- ============================================================

CREATE OR REPLACE VIEW vw_customer_rfm AS

WITH order_values AS (
    SELECT
        oi.order_id,
        SUM(oi.price + oi.freight_value) AS order_value
    FROM order_items oi
    GROUP BY oi.order_id
),

customer_orders AS (
    SELECT
        c.customer_unique_id,
        o.order_id,
        o.order_purchase_timestamp,
        COALESCE(ov.order_value, 0) AS order_value

    FROM orders o

    JOIN customers c
        ON o.customer_id = c.customer_id

    LEFT JOIN order_values ov
        ON o.order_id = ov.order_id

    WHERE o.order_status = 'delivered'
),

customer_metrics AS (
    SELECT
        customer_unique_id,

        COUNT(DISTINCT order_id) AS frequency,

        SUM(order_value) AS monetary,

        AVG(order_value) AS average_order_value,

        MAX(order_purchase_timestamp) AS last_purchase

    FROM customer_orders

    GROUP BY customer_unique_id
),

reference_date AS (
    SELECT
        MAX(order_purchase_timestamp) + INTERVAL '1 day'
            AS reference_date
    FROM customer_orders
)

SELECT
    cm.customer_unique_id,

    cm.frequency,

    cm.monetary,

    ROUND(cm.average_order_value, 2) AS average_order_value,

    cm.last_purchase,

    ROUND(
        (
            EXTRACT(
                EPOCH FROM (rd.reference_date - cm.last_purchase)
            ) / 86400
        )::numeric,
        0
    )::integer AS recency_days

FROM customer_metrics cm

CROSS JOIN reference_date rd;


-- ============================================================
-- VIEW 6 : CUSTOMER SATISFACTION
-- Grain: one row per review
-- ============================================================

CREATE OR REPLACE VIEW vw_customer_satisfaction AS

SELECT
    r.review_id,
    r.order_id,

    c.customer_unique_id,

    r.review_score,

    r.review_creation_date,
    r.review_answer_timestamp,

    CASE
        WHEN r.review_comment_message IS NOT NULL
         AND TRIM(r.review_comment_message) <> ''
            THEN TRUE
        ELSE FALSE
    END AS has_review_comment,

    o.order_status,

    o.order_delivered_customer_date,
    o.order_estimated_delivery_date,

    CASE
        WHEN o.order_delivered_customer_date IS NULL
          OR o.order_estimated_delivery_date IS NULL
            THEN NULL
        WHEN o.order_delivered_customer_date
             <= o.order_estimated_delivery_date
            THEN TRUE
        ELSE FALSE
    END AS is_on_time

FROM order_reviews r

JOIN orders o
    ON r.order_id = o.order_id

JOIN customers c
    ON o.customer_id = c.customer_id;


-- ============================================================
-- VIEW 7 : PAYMENT METHOD ANALYSIS
-- Grain: one row per payment method
-- ============================================================

CREATE OR REPLACE VIEW vw_payment_method AS

SELECT
    op.payment_type,

    COUNT(*) AS payment_records,

    COUNT(DISTINCT op.order_id) AS total_orders,

    SUM(op.payment_value) AS total_payment_value,

    ROUND(AVG(op.payment_value), 2) AS average_payment_value,

    ROUND(AVG(op.payment_installments), 2)
        AS average_installments

FROM order_payments op

GROUP BY op.payment_type;


-- ============================================================
-- END OF ANALYTICAL VIEWS
-- ============================================================
