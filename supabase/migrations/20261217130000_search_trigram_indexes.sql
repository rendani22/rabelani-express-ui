-- Trigram (pg_trgm) GIN indexes for the columns the app searches with ILIKE.
--
-- The existing btree indexes on these columns (idx_packages_reference,
-- idx_receiver_profiles_name, …) only serve exact / left-anchored, case-
-- sensitive matches. Every search below is case-insensitive and most are
-- `%term%`, so they all ran as sequential scans:
--
--   packages          reference, po_number, receiver_email   orders search box (OR of three ILIKEs)
--   packages          notes                                  "delivered" filter: ILIKE '%delivery photo%'
--                     po_number                              PO edit: packages ILIKE po_number
--   receiver_profiles name, surname                          orders search → receiver name lookup
--                     email                                  invite-customer: ILIKE email (case-insensitive equality)
--   package_items     description                            orders search → item description lookup
--   purchase_orders   po_number                              getPurchaseOrderIdByNumber: ILIKE po_number
--   companies         name                                   createCompany duplicate check: ILIKE name
--
-- A GIN trigram index serves ILIKE with or without wildcards, so one index per
-- column covers both shapes, and the planner combines them (BitmapOr) for the
-- OR'd orders search. Terms shorter than 3 characters still scan — trigrams
-- need at least one full trigram to narrow anything.
--
-- pg_trgm is created in `extensions` (Supabase convention). If it is already
-- installed elsewhere (e.g. enabled from the dashboard into `public`), the
-- opclass is looked up in whatever schema it actually lives in, so this
-- migration works either way.
--
-- Plain CREATE INDEX (not CONCURRENTLY): migrations run inside a transaction,
-- where CONCURRENTLY is not allowed. Each build briefly blocks writes to its
-- table.

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;

DO $$
DECLARE
  v_schema text;
  v_idx    record;
BEGIN
  SELECT n.nspname INTO v_schema
  FROM pg_extension e
  JOIN pg_namespace n ON n.oid = e.extnamespace
  WHERE e.extname = 'pg_trgm';

  FOR v_idx IN
    SELECT * FROM (VALUES
      ('idx_packages_reference_trgm',          'packages',          'reference'),
      ('idx_packages_po_number_trgm',          'packages',          'po_number'),
      ('idx_packages_receiver_email_trgm',     'packages',          'receiver_email'),
      ('idx_packages_notes_trgm',              'packages',          'notes'),
      ('idx_receiver_profiles_name_trgm',      'receiver_profiles', 'name'),
      ('idx_receiver_profiles_surname_trgm',   'receiver_profiles', 'surname'),
      ('idx_receiver_profiles_email_trgm',     'receiver_profiles', 'email'),
      ('idx_package_items_description_trgm',   'package_items',     'description'),
      ('idx_purchase_orders_po_number_trgm',   'purchase_orders',   'po_number'),
      ('idx_companies_name_trgm',              'companies',         'name')
    ) AS t(index_name, table_name, column_name)
  LOOP
    EXECUTE format(
      'CREATE INDEX IF NOT EXISTS %I ON public.%I USING gin (%I %I.gin_trgm_ops)',
      v_idx.index_name, v_idx.table_name, v_idx.column_name, v_schema
    );
  END LOOP;
END;
$$;
