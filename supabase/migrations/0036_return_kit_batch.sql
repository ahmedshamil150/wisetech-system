-- ============================================================
-- 0036: A RETURNED MACHINE KEEPS ITS KIT VISIBLE
--
-- A machine and its probe/printer travel together, but only the machine
-- row was joining the current batch on a return. An imported (BATCH-OLD)
-- machine came back to Main Inventory while its old-batch probe/printer
-- stayed in batch 30, which the Inventory page's batch filter hides. The
-- kit then looked lost even though it was attached to a visible machine.
--
-- Both return functions now move an old-batch kit member onto the
-- machine's batch whenever the machine lands on Main Inventory. Only rows
-- still in BATCH-OLD (id 30) are touched; current stock is never
-- rewritten, and no status, location or history row is removed.
-- ============================================================

-- ------------------------------------------------------------
-- return_to_inventory: carry the kit's batch with the machine
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.return_to_inventory(
    p_item_type   text,
    p_item_id     bigint,
    p_date        text DEFAULT NULL,
    p_notes       text DEFAULT NULL,
    p_destination text DEFAULT 'inventory'
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_table       text;
    v_rec         record;
    v_from        text;
    v_to          text;
    v_new_status  text;
    v_mstatus     text;
    v_clear_link  boolean := false;
    v_batch       bigint;
    v_kit_batch   bigint;
    v_kit         record;
    v_reason      text;
    v_id          bigint;
BEGIN
    v_table := CASE p_item_type
                   WHEN 'machine' THEN 'machines'
                   WHEN 'probe'   THEN 'probes'
                   WHEN 'printer' THEN 'printers'
                   WHEN 'part'    THEN 'parts'
                   ELSE NULL END;
    IF v_table IS NULL THEN
        RAISE EXCEPTION 'unknown item type: %', p_item_type;
    END IF;
    IF p_destination NOT IN ('inventory', 'workshop', 'basement') THEN
        RAISE EXCEPTION 'unknown destination: %', p_destination;
    END IF;

    IF v_table = 'machines' THEN
        EXECUTE 'SELECT id, status, current_location, batch_id, '
                'NULL::bigint AS assigned_machine_id '
                'FROM machines WHERE id = $1'
            INTO v_rec USING p_item_id;
    ELSE
        EXECUTE format(
            'SELECT id, status, current_location, batch_id, '
            'assigned_machine_id FROM %I WHERE id = $1', v_table)
            INTO v_rec USING p_item_id;
    END IF;

    -- note: EXECUTE ... INTO does not set FOUND, check the record instead
    IF v_rec IS NULL THEN
        RAISE EXCEPTION 'item % not found in %', p_item_id, v_table;
    END IF;

    v_from := v_rec.current_location;

    IF p_destination = 'workshop' THEN
        v_to := 'Workshop';
        v_new_status := 'With Workshop';
        v_reason := 'Returned to workshop';
    ELSIF p_destination = 'basement' THEN
        v_to := 'Basement';
        v_new_status := CASE
            WHEN p_item_type = 'machine' THEN 'In Stock'
            WHEN v_rec.assigned_machine_id IS NOT NULL THEN 'With Machine'
            ELSE 'Available' END;
        v_reason := 'Returned to basement';
    ELSE
        v_to := 'Company';
        v_reason := 'Returned to inventory';

        IF p_item_type = 'machine' THEN
            v_new_status := 'In Stock';
        ELSIF v_rec.assigned_machine_id IS NOT NULL THEN
            SELECT status INTO v_mstatus
              FROM machines WHERE id = v_rec.assigned_machine_id;
            IF FOUND AND v_mstatus NOT IN ('Sold', 'Archived') THEN
                v_new_status := 'With Machine';
            ELSE
                -- its machine is gone: a free part again
                v_new_status := 'Available';
                v_clear_link := true;
            END IF;
        ELSE
            v_new_status := 'Available';
        END IF;

        -- Imported stock that comes back to the main Inventory list must
        -- join the current batch; otherwise the batch filter keeps it
        -- hidden for ever.
        IF v_rec.batch_id = 30 THEN
            SELECT NULLIF(value, '')::bigint INTO v_batch
              FROM app_settings WHERE key = 'current_batch_id' LIMIT 1;
            IF v_batch IS NULL THEN
                SELECT id INTO v_batch
                  FROM batches WHERE code <> 'BATCH-OLD'
                  ORDER BY id DESC LIMIT 1;
            END IF;
        END IF;
    END IF;

    IF v_batch IS NOT NULL THEN
        EXECUTE format(
            'UPDATE %I SET status = $1, current_location = $2, '
            'batch_id = $3 WHERE id = $4', v_table)
            USING v_new_status, v_to, v_batch, p_item_id;
    ELSE
        EXECUTE format(
            'UPDATE %I SET status = $1, current_location = $2 WHERE id = $3',
            v_table)
            USING v_new_status, v_to, p_item_id;
    END IF;

    IF v_table <> 'machines' THEN
        EXECUTE format(
            'UPDATE %I SET assigned_machine_id = $1 WHERE id = $2', v_table)
            USING CASE WHEN v_clear_link THEN NULL
                       ELSE v_rec.assigned_machine_id END,
                  p_item_id;
    END IF;

    -- The kit lives with the machine. If the machine is on Main
    -- Inventory, its old-batch probes and printers must be on that batch
    -- too - their status and history stay exactly as they were.
    --
    -- Best effort per row: the old side may hold a serial that is also
    -- active on the current side (a buy-back or a legacy duplicate). The
    -- unique index rejects that move, and one such row must not make the
    -- whole machine return fail - that member stays on the old side for
    -- a human to resolve.
    IF p_item_type = 'machine' AND p_destination = 'inventory' THEN
        v_kit_batch := COALESCE(v_batch, v_rec.batch_id);
        IF v_kit_batch IS NOT NULL AND v_kit_batch <> 30 THEN
            FOR v_kit IN SELECT id FROM probes
                          WHERE assigned_machine_id = p_item_id
                            AND batch_id = 30 LOOP
                BEGIN
                    UPDATE probes SET batch_id = v_kit_batch
                     WHERE id = v_kit.id;
                EXCEPTION WHEN unique_violation THEN NULL;
                END;
            END LOOP;
            FOR v_kit IN SELECT id FROM printers
                          WHERE assigned_machine_id = p_item_id
                            AND batch_id = 30 LOOP
                BEGIN
                    UPDATE printers SET batch_id = v_kit_batch
                     WHERE id = v_kit.id;
                EXCEPTION WHEN unique_violation THEN NULL;
                END;
            END LOOP;
        END IF;
    END IF;

    -- a found item is not missing any more
    DELETE FROM flags
     WHERE item_kind = p_item_type AND item_id = p_item_id
       AND note = 'Missing';

    -- leaving the workshop drops the old room label
    IF p_item_type = 'machine' AND p_destination <> 'workshop' THEN
        DELETE FROM flags
         WHERE item_kind = 'machine' AND item_id = p_item_id
           AND note IN ('Room 1', 'Room 2', 'Room 3', 'Lounge', 'Workarea',
                        'Unassigned', 'Capasse II', 'Apron');
    END IF;

    INSERT INTO movements (
        movement_type, movement_date,
        machine_id, probe_id, printer_id, part_id,
        from_location, to_location, reason, notes,
        actor_id, group_ref, reference
    ) VALUES (
        'Return',
        COALESCE(p_date, to_char(now(), 'DD-MM-YYYY')),
        CASE WHEN p_item_type = 'machine' THEN p_item_id END,
        CASE WHEN p_item_type = 'probe'   THEN p_item_id END,
        CASE WHEN p_item_type = 'printer' THEN p_item_id END,
        CASE WHEN p_item_type = 'part'    THEN p_item_id END,
        v_from, v_to, v_reason, p_notes,
        auth.uid(), new_group_ref(), next_movement_reference()
    )
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.return_to_inventory(text, bigint, text, text,
                                                      text)
    TO authenticated;

-- ------------------------------------------------------------
-- return_item_to_stock: kit joins the machine's batch on Inventory
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.return_item_to_stock(
    p_item_type  text,
    p_item_id    bigint,
    p_destination text,
    p_date       text DEFAULT NULL,
    p_notes      text DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_table      text;
    v_rec        record;
    v_from       text;
    v_to         text;
    v_status     text;
    v_reason     text;
    v_group      text;
    v_batch      bigint;
    v_kit_batch  bigint;
    v_kit_table  text;
    v_kit_kind   text;
    v_kit        record;
    v_kit_status text;
    v_id         bigint;
BEGIN
    v_table := CASE p_item_type
                   WHEN 'machine' THEN 'machines'
                   WHEN 'probe'   THEN 'probes'
                   WHEN 'printer' THEN 'printers'
                   WHEN 'part'    THEN 'parts'
                   ELSE NULL END;
    IF v_table IS NULL THEN
        RAISE EXCEPTION 'unknown item type: %', p_item_type;
    END IF;
    IF p_destination NOT IN ('inventory', 'workshop', 'basement') THEN
        RAISE EXCEPTION 'unknown destination: %', p_destination;
    END IF;

    IF v_table = 'machines' THEN
        EXECUTE 'SELECT id, status, current_location, batch_id, '
                'NULL::bigint AS assigned_machine_id '
                'FROM machines WHERE id = $1'
            INTO v_rec USING p_item_id;
    ELSE
        EXECUTE format(
            'SELECT id, status, current_location, batch_id, '
            'assigned_machine_id FROM %I WHERE id = $1', v_table)
            INTO v_rec USING p_item_id;
    END IF;
    IF v_rec IS NULL THEN
        RAISE EXCEPTION 'item % not found in %', p_item_id, v_table;
    END IF;

    v_from := v_rec.current_location;
    v_group := new_group_ref();

    IF p_destination = 'workshop' THEN
        v_to := 'Workshop';
        v_status := 'With Workshop';
        v_reason := 'Returned to workshop';
    ELSIF p_destination = 'basement' THEN
        v_to := 'Basement';
        v_status := CASE
            WHEN p_item_type = 'machine' THEN 'In Stock'
            WHEN v_rec.assigned_machine_id IS NOT NULL THEN 'With Machine'
            ELSE 'Available' END;
        v_reason := 'Returned to basement';
    ELSE
        v_to := 'Company';
        v_status := CASE
            WHEN p_item_type = 'machine' THEN 'In Stock'
            WHEN v_rec.assigned_machine_id IS NOT NULL THEN 'With Machine'
            ELSE 'Available' END;
        v_reason := 'Returned to inventory';
        -- old-side stock joins the current batch when it comes back to
        -- the main Inventory list
        IF v_rec.batch_id = 30 THEN
            SELECT NULLIF(value, '')::bigint INTO v_batch
              FROM app_settings WHERE key = 'current_batch_id' LIMIT 1;
        END IF;
    END IF;

    IF v_batch IS NOT NULL THEN
        EXECUTE format(
            'UPDATE %I SET status = $1, current_location = $2, '
            'batch_id = $3 WHERE id = $4', v_table)
            USING v_status, v_to, v_batch, p_item_id;
    ELSE
        EXECUTE format(
            'UPDATE %I SET status = $1, current_location = $2 WHERE id = $3',
            v_table)
            USING v_status, v_to, p_item_id;
    END IF;

    DELETE FROM flags
     WHERE item_kind = p_item_type AND item_id = p_item_id
       AND note = 'Missing';

    -- leaving the workshop drops the old room label
    IF p_item_type = 'machine' AND p_destination <> 'workshop' THEN
        DELETE FROM flags
         WHERE item_kind = 'machine' AND item_id = p_item_id
           AND note IN ('Room 1', 'Room 2', 'Room 3', 'Lounge', 'Workarea',
                        'Unassigned', 'Capasse II', 'Apron');
    END IF;

    INSERT INTO movements (
        movement_type, movement_date,
        machine_id, probe_id, printer_id, part_id,
        from_location, to_location, reason, notes,
        actor_id, group_ref, reference
    ) VALUES (
        'Return',
        COALESCE(p_date, to_char(now(), 'DD-MM-YYYY')),
        CASE WHEN p_item_type = 'machine' THEN p_item_id END,
        CASE WHEN p_item_type = 'probe'   THEN p_item_id END,
        CASE WHEN p_item_type = 'printer' THEN p_item_id END,
        CASE WHEN p_item_type = 'part'    THEN p_item_id END,
        v_from, v_to, v_reason, p_notes,
        auth.uid(), v_group, next_movement_reference()
    )
    RETURNING id INTO v_id;

    -- a machine brings its kit along, and every kit member gets its own
    -- Return row so its history says where it came back to
    IF p_item_type = 'machine' THEN
        FOR v_kit_table, v_kit_kind IN
            SELECT * FROM (VALUES ('probes', 'probe'),
                                  ('printers', 'printer'),
                                  ('parts', 'part')) AS t(tbl, kind)
        LOOP
            FOR v_kit IN EXECUTE format(
                'SELECT id, status, current_location FROM %I '
                'WHERE assigned_machine_id = $1', v_kit_table)
                USING p_item_id
            LOOP
                IF v_kit.status IN ('Sold', 'Archived') THEN
                    CONTINUE;
                END IF;

                v_kit_status := CASE
                    WHEN p_destination = 'workshop' THEN 'With Workshop'
                    WHEN p_destination = 'inventory' THEN 'With Machine'
                    ELSE v_kit.status END;

                -- on Main Inventory the kit must be on the machine's
                -- batch (not the old one) to stay visible with it
                v_kit_batch := CASE
                    WHEN p_destination = 'inventory'
                        THEN COALESCE(v_batch, v_rec.batch_id)
                    ELSE NULL END;

                IF v_kit_batch IS NOT NULL THEN
                    -- a serial that already exists on the current side
                    -- must not block the return; that row stays on the
                    -- old side and still gets its status/location
                    BEGIN
                        EXECUTE format(
                            'UPDATE %I SET status = $1, current_location = $2, '
                            'batch_id = $3 WHERE id = $4', v_kit_table)
                            USING v_kit_status, v_to, v_kit_batch, v_kit.id;
                    EXCEPTION WHEN unique_violation THEN
                        EXECUTE format(
                            'UPDATE %I SET status = $1, current_location = $2 '
                            'WHERE id = $3', v_kit_table)
                            USING v_kit_status, v_to, v_kit.id;
                    END;
                ELSE
                    EXECUTE format(
                        'UPDATE %I SET status = $1, current_location = $2 '
                        'WHERE id = $3', v_kit_table)
                        USING v_kit_status, v_to, v_kit.id;
                END IF;

                DELETE FROM flags
                 WHERE item_kind = v_kit_kind AND item_id = v_kit.id
                   AND note = 'Missing';

                INSERT INTO movements (
                    movement_type, movement_date,
                    machine_id, probe_id, printer_id, part_id,
                    from_location, to_location, reason, notes,
                    actor_id, group_ref, reference
                ) VALUES (
                    'Return',
                    COALESCE(p_date, to_char(now(), 'DD-MM-YYYY')),
                    CASE WHEN v_kit_kind = 'machine' THEN v_kit.id END,
                    CASE WHEN v_kit_kind = 'probe'   THEN v_kit.id END,
                    CASE WHEN v_kit_kind = 'printer' THEN v_kit.id END,
                    CASE WHEN v_kit_kind = 'part'    THEN v_kit.id END,
                    v_kit.current_location, v_to, v_reason, p_notes,
                    auth.uid(), v_group, next_movement_reference()
                );
            END LOOP;
        END LOOP;
    END IF;

    RETURN v_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.return_item_to_stock(text, bigint, text,
                                                      text, text)
    TO authenticated;
