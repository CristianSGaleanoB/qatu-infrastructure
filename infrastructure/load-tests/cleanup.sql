-- Deletes everything seed.sql created and the purchases made on it.
-- Every statement is limited to marked rows: users with an email ending in
-- @loadtest.qatu.invalid and an iam_id starting qatu-loadtest-, and categories,
-- stores and products whose slug starts with loadtest-.
BEGIN;

-- purchases reference users and products with ON DELETE RESTRICT.
DELETE FROM purchases
WHERE product_id IN (
    SELECT p.id FROM products p JOIN stores s ON s.id = p.store_id
    WHERE s.slug LIKE 'loadtest-%' AND p.slug LIKE 'loadtest-%')
  OR buyer_id IN (SELECT id FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid')
  OR seller_id IN (SELECT id FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid');

DELETE FROM product_ratings
WHERE product_id IN (
    SELECT p.id FROM products p JOIN stores s ON s.id = p.store_id
    WHERE s.slug LIKE 'loadtest-%' AND p.slug LIKE 'loadtest-%')
  OR buyer_id IN (SELECT id FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid');

DELETE FROM products
WHERE slug LIKE 'loadtest-%'
  AND store_id IN (SELECT id FROM stores WHERE slug LIKE 'loadtest-%');

DELETE FROM stores WHERE slug LIKE 'loadtest-%';

DELETE FROM categories WHERE slug LIKE 'loadtest-%';

-- Cascades only reach rows that belong to these users.
DELETE FROM users WHERE iam_id LIKE 'qatu-loadtest-%' AND email LIKE '%@loadtest.qatu.invalid';

COMMIT;
