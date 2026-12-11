-- Seeds the catalogue and buyers for checkout.js and resets the test state.
-- Run it with psql variables: -v buyers=<n> -v flash_stock=<n>.
-- It is idempotent. Every row it writes or deletes carries a marker:
--   users: email ending in @loadtest.qatu.invalid and iam_id starting qatu-loadtest-
--   categories, stores and products: slug starting loadtest-
-- Rows without a marker are never read for deletion or update.
BEGIN;

-- Reset: purchases of seeded products go first (purchases reference products
-- and users with ON DELETE RESTRICT). Stock and sales are restored by the
-- upserts below.
DELETE FROM purchases
WHERE product_id IN (
  SELECT p.id FROM products p JOIN stores s ON s.id = p.store_id
  WHERE s.slug LIKE 'loadtest-%' AND p.slug LIKE 'loadtest-%'
);

INSERT INTO users (iam_id, email, full_name, role, is_active, email_verified)
SELECT 'qatu-loadtest-seller-' || n, 'loadtest-seller-' || n || '@loadtest.qatu.invalid',
       'Loadtest Seller ' || n, 'seller', TRUE, TRUE
FROM generate_series(1, 5) AS n
ON CONFLICT (iam_id) DO UPDATE SET is_active = TRUE, role = EXCLUDED.role;

INSERT INTO users (iam_id, email, full_name, role, is_active, email_verified)
SELECT 'qatu-loadtest-buyer-' || n, 'loadtest-buyer-' || n || '@loadtest.qatu.invalid',
       'Loadtest Buyer ' || n, 'buyer', TRUE, TRUE
FROM generate_series(1, :buyers) AS n
ON CONFLICT (iam_id) DO UPDATE SET is_active = TRUE, role = EXCLUDED.role;

INSERT INTO categories (name, slug, description)
SELECT 'Loadtest Category ' || n, 'loadtest-category-' || n, 'Seeded category for the load test'
FROM generate_series(1, 8) AS n
ON CONFLICT (slug) DO UPDATE SET is_active = TRUE;

INSERT INTO stores (seller_id, name, slug, description)
SELECT u.id, 'Loadtest Store ' || n, 'loadtest-store-' || n, 'Seeded store for the load test'
FROM generate_series(1, 5) AS n
JOIN users u ON u.iam_id = 'qatu-loadtest-seller-' || n
ON CONFLICT (slug) DO UPDATE SET is_active = TRUE;

-- 400 products spread over the stores and categories. created_at differs per
-- row so the paginated listing has a stable order.
INSERT INTO products (store_id, category_id, name, slug, description, price, stock, sku, status, total_sales, created_at)
SELECT s.id, c.id, 'Loadtest Product ' || n, 'loadtest-product-' || n,
       'Seeded product ' || n || ' for the load test', 10 + (n % 90) + 0.99, 1000000, 'LT-' || n,
       'active', 0, now() - n * interval '1 second'
FROM generate_series(1, 400) AS n
JOIN stores s ON s.slug = 'loadtest-store-' || (((n - 1) % 5) + 1)
JOIN categories c ON c.slug = 'loadtest-category-' || (((n - 1) % 8) + 1)
ON CONFLICT (store_id, slug) DO UPDATE
  SET stock = EXCLUDED.stock, total_sales = 0, status = 'active', price = EXCLUDED.price;

INSERT INTO products (store_id, category_id, name, slug, description, price, stock, sku, status, total_sales, created_at)
SELECT s.id, c.id, 'Flash Sale Loadtest', 'loadtest-flash-sale',
       'Small stock that many buyers want at the same time', 19.90, :flash_stock, 'LT-FLASH',
       'active', 0, now()
FROM stores s, categories c
WHERE s.slug = 'loadtest-store-1' AND c.slug = 'loadtest-category-1'
ON CONFLICT (store_id, slug) DO UPDATE
  SET stock = EXCLUDED.stock, total_sales = 0, status = 'active', price = EXCLUDED.price;

COMMIT;

SELECT (SELECT count(*) FROM products p JOIN stores s ON s.id = p.store_id
        WHERE s.slug LIKE 'loadtest-%' AND p.slug LIKE 'loadtest-%') || ',' ||
       (SELECT count(*) FROM users WHERE iam_id LIKE 'qatu-loadtest-buyer-%'
          AND email LIKE '%@loadtest.qatu.invalid');
