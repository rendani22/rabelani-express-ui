-- Remove N+1 query patterns.
--
-- 1. adjust_inventory_quantities(p_deltas jsonb)
--    Applies many signed stock deltas in ONE statement and returns the exact
--    before/after quantity per item. Replaces:
--      * the browser's "read quantities, then one decrement_inventory_quantity
--        RPC per item, then one movement insert per item" (src/lib/api/inventory.ts)
--      * update-package's "one UPDATE inventory_items per item" loop, which was
--        also a read-modify-write race (it wrote back quantity + delta computed
--        from a value read earlier in the request).
--    Duplicate item ids are summed. Stock may go negative (see
--    20260517123000_allow_negative_inventory). Unknown ids are ignored, as the
--    single-item RPC did.
--
--    Authorization mirrors decrement_inventory_quantity (phase 2) and also
--    admits service_role, so the update-package edge function can call it with
--    its admin client.
--
-- 2. detect_overdue_and_stuck_packages()
--    The sweep looped over every active package and ran four lookups per row
--    (two package_status_history max() reads, two notifications EXISTS checks).
--    The lookups are now one set-based query; the loop only visits packages
--    that actually need a notification. Behaviour is unchanged.

-- ---------------------------------------------------------------------------
-- 1. Batched stock adjustment
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.adjust_inventory_quantities(p_deltas jsonb)
RETURNS TABLE (item_id uuid, quantity_before integer, quantity_after integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
  IF COALESCE(auth.role(), current_setting('request.jwt.claim.role', true), '') <> 'service_role'
     AND NOT COALESCE(
       public.has_permission('inventory.update')
       OR public.has_permission('inventory.restock')
       OR public.has_permission('orders.create')
       OR public.has_permission('orders.update'),
       false
     ) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = '42501';
  END IF;

  IF p_deltas IS NULL OR jsonb_typeof(p_deltas) <> 'array' THEN
    RAISE EXCEPTION 'p_deltas must be a JSON array of {item_id, delta}'
      USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  WITH d AS (
    SELECT x.item_id, SUM(x.delta)::integer AS delta
    FROM jsonb_to_recordset(p_deltas) AS x(item_id uuid, delta integer)
    WHERE x.item_id IS NOT NULL AND x.delta IS NOT NULL
    GROUP BY x.item_id
  )
  UPDATE public.inventory_items i
  SET quantity = i.quantity + d.delta
  FROM d
  WHERE i.id = d.item_id
    AND d.delta <> 0
  RETURNING i.id, i.quantity - d.delta, i.quantity;
END;
$$;

REVOKE ALL ON FUNCTION public.adjust_inventory_quantities(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.adjust_inventory_quantities(jsonb) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Set-based overdue / stuck sweep
-- ---------------------------------------------------------------------------

create or replace function "public"."detect_overdue_and_stuck_packages"()
  returns integer
  language plpgsql
  security definer
  set search_path = public
as $function$
declare
  v_cfg   record;
  v_pkg   record;
  v_total integer := 0;
begin
  select * into v_cfg from public.notification_settings where id = true;
  if not found then
    return 0;
  end if;

  for v_pkg in
    with active as (
      select p.id, p.status, p.updated_at
      from public.packages p
      where p.deleted_at is null
        and p.status in ('pending', 'notified', 'in_transit', 'ready_for_collection')
    ),
    hist as (
      select h.package_id,
             max(h.changed_at) as last_change,
             max(h.changed_at) filter (where h.status = a.status::text) as entered
      from public.package_status_history h
      join active a on a.id = h.package_id
      group by h.package_id
    ),
    recent as (
      select n.package_id,
             bool_or(n.event = 'overdue' and n.created_at > now() - interval '24 hours') as overdue_recent,
             bool_or(n.event = 'stuck'   and n.created_at > now() - interval '3 days')   as stuck_recent
      from public.notifications n
      join active a on a.id = n.package_id
      where n.event in ('overdue', 'stuck')
        and n.created_at > now() - interval '3 days'
      group by n.package_id
    ),
    eval as (
      select a.id,
             a.status,
             coalesce(h.entered, a.updated_at)     as entered,
             coalesce(h.last_change, a.updated_at) as last_change,
             coalesce(r.overdue_recent, false)     as overdue_recent,
             coalesce(r.stuck_recent, false)       as stuck_recent
      from active a
      left join hist h   on h.package_id = a.id
      left join recent r on r.package_id = a.id
    )
    select e.id,
           -- OVERDUE — only for the two "waiting" statuses, deduped within 24h.
           (not e.overdue_recent and (
              (e.status = 'in_transit'
                 and e.entered < now() - make_interval(hours => v_cfg.overdue_in_transit_hours))
           or (e.status = 'ready_for_collection'
                 and e.entered < now() - make_interval(hours => v_cfg.overdue_ready_hours))
           )) as is_overdue,
           e.status = 'in_transit' as in_transit,
           -- STUCK — no movement in stuck_days, re-alerting at most every 3 days.
           (not e.stuck_recent
              and e.last_change < now() - make_interval(days => v_cfg.stuck_days)) as is_stuck
    from eval e
  loop
    continue when not (v_pkg.is_overdue or v_pkg.is_stuck);

    if v_pkg.is_overdue then
      if v_pkg.in_transit then
        v_total := v_total + public.notify_package_exception(
          v_pkg.id, 'overdue', '⏰',
          'Overdue — still in transit',
          'This parcel has been out for delivery longer than expected and has not been delivered.'
        );
      else
        v_total := v_total + public.notify_package_exception(
          v_pkg.id, 'overdue', '⏰',
          'Overdue — awaiting collection',
          'This parcel has been waiting at the collection point longer than expected.'
        );
      end if;
    end if;

    if v_pkg.is_stuck then
      v_total := v_total + public.notify_package_exception(
        v_pkg.id, 'stuck', '🕒',
        'No movement in ' || v_cfg.stuck_days || ' days',
        'This parcel has not changed status in a while and may need attention.'
      );
    end if;
  end loop;

  return v_total;
end;
$function$;

grant execute on function "public"."detect_overdue_and_stuck_packages"() to service_role;
