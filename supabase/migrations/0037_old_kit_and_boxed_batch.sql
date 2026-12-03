-- ============================================================
-- 0037: LIVE KIT AND BOXED STOCK JOIN THE CURRENT SIDE
--
-- A few imported (BATCH-OLD) rows are already in live use:
--   * probes / printers fitted to a machine on the current side,
--   * probes sitting in a probe box.
-- Their batch was never updated, so the Inventory page's batch filter
-- kept them hidden even though their machine or box is live. Search
-- then found them only in Boxes (or nowhere at all) - the exact
-- "an item only shows in one place" confusion.
--
-- This migration only moves those rows onto the batch they belong to.
-- Status, location, links and history are untouched, and rows whose
-- serial is already active on the current side are skipped (the serial
-- uniqueness rule) so no data is merged or deleted.
-- ============================================================

DO $$
DECLARE
    v_batch bigint;
BEGIN
    SELECT NULLIF(value, '')::bigint INTO v_batch
      FROM app_settings WHERE key = 'current_batch_id' LIMIT 1;
    IF v_batch IS NULL THEN
        SELECT id INTO v_batch
          FROM batches WHERE code <> 'BATCH-OLD'
          ORDER BY id DESC LIMIT 1;
    END IF;
    IF v_batch IS NULL THEN
        RETURN;
    END IF;

    -- A serial counts as taken when an active current-side row of any
    -- kind carries it. Blank serials are ignored by the stock indexes.
    CREATE TEMP TABLE _taken_serials ON COMMIT DROP AS
    SELECT upper(btrim(serial_number)) AS serial
      FROM machines
     WHERE batch_id IS DISTINCT FROM 30
       AND status <> 'Sold'
       AND coalesce(btrim(serial_number), '') <> ''
    UNION
    SELECT upper(btrim(serial_number)) FROM probes
     WHERE batch_id IS DISTINCT FROM 30
       AND status <> 'Sold'
       AND coalesce(btrim(serial_number), '') <> ''
    UNION
    SELECT upper(btrim(serial_number)) FROM printers
     WHERE batch_id IS DISTINCT FROM 30
       AND status <> 'Sold'
       AND coalesce(btrim(serial_number), '') <> ''
    UNION
    SELECT upper(btrim(serial_number)) FROM parts
     WHERE batch_id IS DISTINCT FROM 30
       AND status <> 'Sold'
       AND coalesce(btrim(serial_number), '') <> '';
    CREATE INDEX ON _taken_serials (serial);

    -- Probes fitted to an active current-side machine follow it.
    UPDATE probes p
       SET batch_id = m.batch_id
      FROM machines m
     WHERE p.assigned_machine_id = m.id
       AND p.batch_id = 30
       AND m.batch_id IS DISTINCT FROM 30
       AND p.status NOT IN ('Sold', 'Archived')
       AND m.status NOT IN ('Sold', 'Archived')
       AND (coalesce(btrim(p.serial_number), '') = ''
            OR NOT EXISTS (SELECT 1 FROM _taken_serials t
                            WHERE t.serial = upper(btrim(p.serial_number))));

    -- Printers fitted to an active current-side machine follow it.
    UPDATE printers p
       SET batch_id = m.batch_id
      FROM machines m
     WHERE p.assigned_machine_id = m.id
       AND p.batch_id = 30
       AND m.batch_id IS DISTINCT FROM 30
       AND p.status NOT IN ('Sold', 'Archived')
       AND m.status NOT IN ('Sold', 'Archived')
       AND (coalesce(btrim(p.serial_number), '') = ''
            OR NOT EXISTS (SELECT 1 FROM _taken_serials t
                            WHERE t.serial = upper(btrim(p.serial_number))));

    -- Parts fitted to an active current-side machine follow it.
    UPDATE parts p
       SET batch_id = m.batch_id
      FROM machines m
     WHERE p.assigned_machine_id = m.id
       AND p.batch_id = 30
       AND m.batch_id IS DISTINCT FROM 30
       AND p.status NOT IN ('Sold', 'Archived')
       AND m.status NOT IN ('Sold', 'Archived')
       AND (coalesce(btrim(p.serial_number), '') = ''
            OR NOT EXISTS (SELECT 1 FROM _taken_serials t
                            WHERE t.serial = upper(btrim(p.serial_number))));

    -- A probe in a box is live stock: the box is a current-side place.
    UPDATE probes p
       SET batch_id = v_batch
     WHERE p.batch_id = 30
       AND p.box_id IS NOT NULL
       AND p.assigned_machine_id IS NULL
       AND p.status NOT IN ('Sold', 'Archived')
       AND (coalesce(btrim(p.serial_number), '') = ''
            OR NOT EXISTS (SELECT 1 FROM _taken_serials t
                            WHERE t.serial = upper(btrim(p.serial_number))));
END $$;
