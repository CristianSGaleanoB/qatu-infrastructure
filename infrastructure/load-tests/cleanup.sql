-- Deletes everything seed.sql created and the purchases made on it.
-- Ownership is decided by the seeded users (iam_id starting qatu-loadtest- and
-- email ending in @loadtest.qatu.invalid), never by a slug prefix: a real store,
-- product or category named like the test data is not touched.
BEGIN;

-- purchases reference users and products with ON DELETE RESTRICT.
DELETE FROM purchases
WHERE buyer_id IN (SELECT id FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid')
   OR seller_id IN (SELECT id FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid')
   OR product_id IN (
     SELECT p.id FROM products p
     JOIN stores s ON s.id = p.store_id
     JOIN users u ON u.id = s.seller_id
     WHERE u.iam_id LIKE 'qatu-loadtest-seller-%' AND u.email LIKE '%@loadtest.qatu.invalid');

-- Removes the seeded stores; their products, images and ratings cascade.
DELETE FROM stores
WHERE seller_id IN (SELECT id FROM users WHERE iam_id LIKE 'qatu-loadtest-seller-%' AND email LIKE '%@loadtest.qatu.invalid');

-- Only the exact seeded categories, and only when no product still uses them.
DELETE FROM categories c
WHERE c.slug ~ '^loadtest-category-[1-8]$'
  AND c.description = 'Seeded category for the load test'
  AND NOT EXISTS (SELECT 1 FROM products p WHERE p.category_id = c.id);

-- Cascades reach only rows tied to these test users: their ratings, seller
-- requests, and any conversation or message someone exchanged with them.
DELETE FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid';

COMMIT;
