\set ON_ERROR_STOP on

BEGIN;

DO $$
BEGIN
  IF current_database() <> 'delivest_f01_demo_local'
     OR NOT EXISTS (SELECT 1 FROM branches WHERE slug = 'demo-center')
     OR NOT EXISTS (SELECT 1 FROM staff WHERE login = 'demo_admin')
     OR (SELECT count(*) FROM products WHERE slug LIKE 'preview-20261112-%') < 20 THEN
    RAISE EXCEPTION 'Expected the seeded local Delivest demo database';
  END IF;
END
$$;

CREATE TEMP TABLE stage_two_demo_products ON COMMIT DROP AS
SELECT DISTINCT b.id AS branch_id, p.id AS product_id, p.slug
FROM branches b
JOIN entity_relations r ON r.from_id = b.id
  AND r.from_entity_type = 'Branch' AND r.to_entity_type = 'Product'
JOIN products p ON p.id = r.to_id
WHERE b.slug = 'demo-center'
  AND p.slug LIKE 'preview-20261112-%'
  AND p.deleted_at IS NULL;

UPDATE products p
SET quantity = fixture.quantity
FROM stage_two_demo_products d
JOIN (VALUES
  ('preview-20261112-1-1', 20), ('preview-20261112-1-2', 14),
  ('preview-20261112-1-3', 8), ('preview-20261112-2-1', 16),
  ('preview-20261112-3-1', 12), ('preview-20261112-4-1', 6)
) AS fixture(slug, quantity) USING (slug)
WHERE p.id = d.product_id AND p.quantity IS NULL;

UPDATE products p
SET suggested = true
FROM stage_two_demo_products d
WHERE p.id = d.product_id
  AND d.slug IN ('preview-20261112-3-1', 'preview-20261112-3-2', 'preview-20261112-4-1', 'preview-20261112-5-1')
  AND NOT p.suggested;

INSERT INTO product_stops (id, product_id, branch_id, source, staff_id, inserted_at, updated_at)
SELECT gen_random_uuid(), d.product_id, d.branch_id, 'manual', s.id, now(), now()
FROM stage_two_demo_products d
CROSS JOIN staff s
WHERE s.login = 'demo_admin'
  AND d.slug IN ('preview-20261112-1-6', 'preview-20261112-3-6', 'preview-20261112-4-4')
ON CONFLICT (branch_id, product_id, source) DO NOTHING;

INSERT INTO popular_products (id, branch_id, product_id, position, inserted_at, updated_at)
SELECT gen_random_uuid(), d.branch_id, d.product_id, fixture.position, now(), now()
FROM stage_two_demo_products d
JOIN (VALUES
  ('preview-20261112-1-1', 1), ('preview-20261112-1-2', 2),
  ('preview-20261112-2-1', 3), ('preview-20261112-3-1', 4),
  ('preview-20261112-5-1', 5)
) AS fixture(slug, position) USING (slug)
ON CONFLICT (branch_id, product_id) DO NOTHING;

INSERT INTO popular_settings (id, branch_id, mode, auto_limit, show_in_menu, show_in_cart, inserted_at, updated_at)
SELECT gen_random_uuid(), b.id, 'manual', 10, true, true, now(), now()
FROM branches b WHERE b.slug = 'demo-center'
ON CONFLICT (branch_id) DO NOTHING;

COMMIT;
