alias Delivest.{Repo, Relations}
alias Delivest.Identity.Branch
alias Delivest.Net.Product
import Ecto.Query

{:ok, _} =
  Repo.transaction(fn ->
    Repo.query!("""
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
    """)

    products =
      Repo.all(
        from b in Branch,
          join: relation in subquery(Relations.Query.edges("Product")),
          on: relation.from_id == b.id,
          join: p in Product,
          on: p.id == relation.to_id,
          where:
            b.slug == "demo-center" and like(p.slug, "preview-20261112-%") and
              is_nil(p.deleted_at),
          distinct: true,
          select: {b.id, p.id, p.slug}
      )

    Repo.query!("""
    CREATE TEMP TABLE stage_two_demo_products
      (branch_id uuid NOT NULL, product_id uuid NOT NULL, slug text NOT NULL)
      ON COMMIT DROP
    """)

    Repo.query!(
      """
      INSERT INTO stage_two_demo_products (branch_id, product_id, slug)
      SELECT branch_id, product_id, slug
      FROM unnest($1::uuid[], $2::uuid[], $3::text[])
        AS fixture(branch_id, product_id, slug)
      """,
      [
        Enum.map(products, fn {branch_id, _, _} -> Ecto.UUID.dump!(branch_id) end),
        Enum.map(products, fn {_, product_id, _} -> Ecto.UUID.dump!(product_id) end),
        Enum.map(products, fn {_, _, slug} -> slug end)
      ]
    )

    Enum.each(
      [
        """
        UPDATE products p
        SET quantity = fixture.quantity
        FROM stage_two_demo_products d
        JOIN (VALUES
          ('preview-20261112-1-1', 20), ('preview-20261112-1-2', 14),
          ('preview-20261112-1-3', 8), ('preview-20261112-2-1', 16),
          ('preview-20261112-3-1', 12), ('preview-20261112-4-1', 6)
        ) AS fixture(slug, quantity) USING (slug)
        WHERE p.id = d.product_id AND p.quantity IS NULL;
        """,
        """
        UPDATE products p
        SET suggested = true
        FROM stage_two_demo_products d
        WHERE p.id = d.product_id
          AND d.slug IN ('preview-20261112-3-1', 'preview-20261112-3-2', 'preview-20261112-4-1', 'preview-20261112-5-1')
          AND NOT p.suggested;
        """,
        """
        INSERT INTO product_stops (id, product_id, branch_id, source, staff_id, inserted_at, updated_at)
        SELECT gen_random_uuid(), d.product_id, d.branch_id, 'manual', s.id, now(), now()
        FROM stage_two_demo_products d
        CROSS JOIN staff s
        WHERE s.login = 'demo_admin'
          AND d.slug IN ('preview-20261112-1-6', 'preview-20261112-3-6', 'preview-20261112-4-4')
        ON CONFLICT (branch_id, product_id, source) DO NOTHING;
        """
      ],
      &Repo.query!/1
    )

    %{rows: rows} =
      Repo.query!("""
        SELECT d.product_id, d.branch_id, fixture.position
        FROM stage_two_demo_products d
        JOIN (VALUES
          ('preview-20261112-1-1', 1), ('preview-20261112-1-2', 2),
          ('preview-20261112-2-1', 3), ('preview-20261112-3-1', 4),
          ('preview-20261112-5-1', 5)
        ) AS fixture(slug, position) USING (slug)
        JOIN products p ON p.id = d.product_id AND p.is_active AND p.deleted_at IS NULL
        ORDER BY d.product_id
      """)

    Enum.each(rows, fn [product, branch, position] ->
      Relations.Links.popular_add!(
        Repo,
        Ecto.UUID.load!(product),
        Ecto.UUID.load!(branch),
        position
      )
    end)

    Repo.query!("""
    INSERT INTO popular_settings (id, branch_id, mode, auto_limit, show_in_menu, show_in_cart, inserted_at, updated_at)
    SELECT gen_random_uuid(), b.id, 'manual', 10, true, true, now(), now()
    FROM branches b WHERE b.slug = 'demo-center'
    ON CONFLICT (branch_id) DO NOTHING;
    """)
  end)
