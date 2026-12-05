\set ON_ERROR_STOP on
BEGIN;

DO $$
BEGIN
  IF current_database() <> 'delivest_f01_demo_local'
    OR NOT EXISTS (SELECT FROM branches WHERE slug = 'demo-center' AND code = 'DCTR')
    OR NOT EXISTS (SELECT FROM staff WHERE login = 'demo_admin')
  THEN
    RAISE EXCEPTION 'Expected the local Delivest demo database';
  END IF;
END $$;

INSERT INTO promotions (id, branch_id, name, description, kind, rules, enabled, starts_at, usage_limit, inserted_at, updated_at)
SELECT fixture.id::uuid, branch.id, fixture.name, 'Локальный демонстрационный сценарий',
       'automatic', fixture.rules, fixture.enabled,
       CASE WHEN fixture.future THEN now() + interval '7 days' END, fixture.uses, now(), now()
FROM branches AS branch
CROSS JOIN (VALUES
  ('dec03a01-0000-4000-8000-000000000001', 'Скидка на корзину', 'then discount 5%', true, false, NULL::integer),
  ('dec03a01-0000-4000-8000-000000000002', 'Зимнее предложение', 'then discount 15%', true, true, 100),
  ('dec03a01-0000-4000-8000-000000000003', 'Будничный обед', 'then discount 7%', false, false, 50)
) AS fixture(id, name, rules, enabled, future, uses)
WHERE branch.slug = 'demo-center'
ON CONFLICT (id) DO NOTHING;

WITH sample_clients AS (
  SELECT id, row_number() OVER (ORDER BY phone) AS fixture
  FROM clients
  WHERE phone BETWEEN '+79990000001' AND '+79990000006'
)
INSERT INTO promo_codes (id, promotion_id, branch_id, client_id, code, usage_limit, issued_by_id, expires_at, inserted_at, updated_at)
SELECT gen_random_uuid(), promotion.id, branch.id, client.id, 'DEMO-GUEST-' || client.fixture,
       2, staff.id, now() + interval '14 days', now(), now()
FROM sample_clients AS client
JOIN branches AS branch ON branch.slug = 'demo-center'
JOIN promotions AS promotion ON promotion.branch_id = branch.id
  AND promotion.kind = 'personal_code' AND promotion.name = 'Вернитесь за пиццей — скидка 10%'
JOIN staff ON staff.login = 'demo_admin'
ON CONFLICT DO NOTHING;

WITH sample_orders AS (
  SELECT ord.id, ord.branch_id, ord.total_amount, payment.id AS payment_id,
         row_number() OVER (ORDER BY ord.inserted_at DESC, ord.id) AS fixture
  FROM orders AS ord
  JOIN branches AS branch ON branch.id = ord.branch_id AND branch.slug = 'demo-center'
  JOIN order_payments AS payment ON payment.order_id = ord.id AND payment.status = 'paid'
  WHERE ord.source = 'demo' AND ord.status = 'completed'
    AND NOT EXISTS (SELECT FROM fiscal_receipts AS receipt WHERE receipt.order_id = ord.id)
  ORDER BY ord.inserted_at DESC, ord.id
  LIMIT 6
)
INSERT INTO fiscal_receipts (id, order_id, branch_id, kind, stage, provider, status, amount, payment_ids, external_id, error, inserted_at, updated_at)
SELECT ('dec03a02-0000-4000-8000-' || lpad(fixture::text, 12, '0'))::uuid,
       id, branch_id, 'sell', 'full_payment', 'demo',
       CASE WHEN fixture <= 3 THEN 'done' ELSE 'fail' END,
       total_amount, ARRAY[payment_id], 'LOCAL-DEMO-' || fixture,
       CASE WHEN fixture > 3 THEN 'Демо: касса недоступна' END, now(), now()
FROM sample_orders
ON CONFLICT DO NOTHING;

-- A read-only report fixture for the unconfigured local advertiser. Keep any
-- account with real credentials or an existing account scope untouched.
UPDATE feature_gates
SET enabled = true, generation = generation + 1, updated_at = now()
WHERE feature = 'yandex_costs' AND scope_key = 'franchise' AND NOT enabled
  AND NOT EXISTS (
    SELECT FROM yandex_ads_settings
    WHERE account_scope IS NOT NULL OR direct_token IS NOT NULL OR direct_token_plain IS NOT NULL
  );

INSERT INTO yandex_ads_costs (id, generation, account, day, campaign_id, campaign_name,
                            cost_micros, impressions, clicks, currency, include_vat, updated_at)
SELECT ('dec03a03-0000-4000-8000-' || lpad((campaign.fixture * 10 + day.ago)::text, 12, '0'))::uuid,
       1, 'unconfigured', current_date - day.ago, 91000 + campaign.fixture, campaign.name,
       (400 + 110 * campaign.fixture + 15 * day.ago) * 1000000, 1100 + day.ago * 110, 50 + day.ago * 8,
       'RUB', false, now()
FROM (VALUES (1, 'Демо · Поиск'), (2, 'Демо · Повторные заказы')) AS campaign(fixture, name)
CROSS JOIN generate_series(0, 6) AS day(ago)
WHERE NOT EXISTS (
  SELECT FROM yandex_ads_settings
  WHERE account_scope IS NOT NULL OR direct_token IS NOT NULL OR direct_token_plain IS NOT NULL
)
ON CONFLICT (id) DO NOTHING;

COMMIT;
