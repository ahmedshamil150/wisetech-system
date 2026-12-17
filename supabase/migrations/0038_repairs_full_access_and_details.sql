-- ============================================================
-- 0038: REPAIRS — FULL ACCESS AND EVERY DETAIL
--
--   * every authenticated team member (viewer or admin) can add,
--     change and remove flags on a repair job (flags.repair_id),
--     matching repair_jobs / repair_items write access from 0005
--   * create_repair_full takes every repair field and every item
--     field (including status, return details, money, quantity and
--     item notes) so a new repair is recorded in one call
-- ============================================================

-- Flags attached to a repair job are manageable by every member.
-- The existing "admin write" policy stays for item/movement flags,
-- and permissive policies are OR-ed together.
DROP POLICY IF EXISTS "members write repairs" ON public.flags;

CREATE POLICY "members write repairs" ON public.flags
    FOR ALL TO authenticated
    USING (repair_id IS NOT NULL)
    WITH CHECK (repair_id IS NOT NULL);

-- One call = customer (found or created) + job with every field +
-- its items with every field.
--
-- p_job keys:
--   customer_name, contact, received_at, delivered_by, problem,
--   accessories, condition, estimated_cost, final_cost,
--   repair_notes, status, returned_at, collected_by, return_notes,
--   money_received, money_received_by
-- p_items: [{"type":"machine","model":"...","serial":"...",
--            "quantity":1,"notes":"..."}, ...]
CREATE OR REPLACE FUNCTION public.create_repair_full(
    p_job   JSONB,
    p_items JSONB DEFAULT '[]'::jsonb
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_customer_name TEXT;
    v_customer_id   BIGINT;
    v_job_id        BIGINT;
    v_entry         RECORD;
    v_model         TEXT;
    v_status        TEXT;
    v_quantity      INTEGER;
BEGIN
    p_job := COALESCE(p_job, '{}'::jsonb);

    v_customer_name := nullif(btrim(coalesce(p_job ->> 'customer_name', '')), '');
    IF v_customer_name IS NULL THEN
        RAISE EXCEPTION 'a name is required - who sent the machine?';
    END IF;
    IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'add at least one item';
    END IF;

    v_status := coalesce(nullif(btrim(coalesce(p_job ->> 'status', '')), ''), 'Received');
    IF v_status NOT IN ('Received', 'In Progress', 'Awaiting Parts', 'Ready', 'Returned', 'Cancelled') THEN
        RAISE EXCEPTION 'unknown repair status: %', v_status;
    END IF;

    SELECT id INTO v_customer_id
      FROM customers
     WHERE lower(name) = lower(v_customer_name)
     ORDER BY id
     LIMIT 1;

    IF v_customer_id IS NULL THEN
        INSERT INTO customers (name, phone, customer_type)
        VALUES (
            v_customer_name,
            nullif(btrim(coalesce(p_job ->> 'contact', '')), ''),
            'Customer'
        )
        RETURNING id INTO v_customer_id;
    END IF;

    INSERT INTO repair_jobs (
        job_number, customer_id, customer_contact, received_at,
        delivered_by, problem_description, accessories_received,
        condition_on_arrival, estimated_cost, final_cost, repair_notes,
        status, returned_at, collected_by, return_notes,
        money_received, money_received_by, actor_id
    ) VALUES (
        next_repair_job_number(),
        v_customer_id,
        nullif(btrim(coalesce(p_job ->> 'contact', '')), ''),
        COALESCE(nullif(btrim(coalesce(p_job ->> 'received_at', '')), ''), to_char(now(), 'DD-MM-YYYY')),
        nullif(btrim(coalesce(p_job ->> 'delivered_by', '')), ''),
        coalesce(p_job ->> 'problem', ''),
        nullif(btrim(coalesce(p_job ->> 'accessories', '')), ''),
        nullif(btrim(coalesce(p_job ->> 'condition', '')), ''),
        nullif(btrim(coalesce(p_job ->> 'estimated_cost', '')), '')::numeric,
        nullif(btrim(coalesce(p_job ->> 'final_cost', '')), '')::numeric,
        nullif(btrim(coalesce(p_job ->> 'repair_notes', '')), ''),
        v_status,
        nullif(btrim(coalesce(p_job ->> 'returned_at', '')), ''),
        nullif(btrim(coalesce(p_job ->> 'collected_by', '')), ''),
        nullif(btrim(coalesce(p_job ->> 'return_notes', '')), ''),
        nullif(btrim(coalesce(p_job ->> 'money_received', '')), '')::numeric,
        nullif(btrim(coalesce(p_job ->> 'money_received_by', '')), ''),
        auth.uid()
    )
    RETURNING id INTO v_job_id;

    FOR v_entry IN SELECT value FROM jsonb_array_elements(p_items) LOOP
        v_model := nullif(btrim(coalesce(v_entry.value ->> 'model', '')), '');
        IF v_model IS NULL THEN
            RAISE EXCEPTION 'every item needs a model';
        END IF;

        v_quantity := COALESCE(nullif(btrim(coalesce(v_entry.value ->> 'quantity', '')), '')::integer, 1);
        IF v_quantity < 1 THEN
            RAISE EXCEPTION 'item quantity must be 1 or more';
        END IF;

        INSERT INTO repair_items (
            repair_job_id, equipment_type, name_model, serial_number,
            quantity, notes
        ) VALUES (
            v_job_id,
            CASE WHEN v_entry.value ->> 'type' IN ('machine', 'probe', 'printer', 'other')
                 THEN v_entry.value ->> 'type' ELSE 'machine' END,
            v_model,
            nullif(btrim(coalesce(v_entry.value ->> 'serial', '')), ''),
            v_quantity,
            nullif(btrim(coalesce(v_entry.value ->> 'notes', '')), '')
        );
    END LOOP;

    RETURN v_job_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_repair_full(JSONB, JSONB)
    TO authenticated;
