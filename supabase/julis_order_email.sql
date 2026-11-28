-- Juli's Studios: let each new order send Juli one sale + low-stock email.
-- julis_place_order now returns {"id": ..., "token": ...}; the token can be
-- traded once for the order details via julis_order_for_email. Safe to re-run.
alter table public.julis_orders add column if not exists email_token text;
alter table public.julis_orders add column if not exists item_ids bigint[];

drop function if exists public.julis_place_order(jsonb, jsonb);
create function public.julis_place_order(p_order jsonb, p_items jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  item jsonb;
  qty  int;
  new_id bigint;
  tok text := encode(extensions.gen_random_bytes(18), 'hex');
begin
  if p_order is null or jsonb_typeof(p_order) <> 'object' then
    raise exception 'order must be a JSON object';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'items must be a non-empty JSON array';
  end if;

  insert into public.julis_orders
    (customer_name, phone, address, payment_method, items, subtotal, shipping, handling, total,
     shipping_service, email_token, item_ids)
  select r.customer_name, r.phone, r.address, r.payment_method, r.items,
         r.subtotal, r.shipping, r.handling, r.total, left(coalesce(r.shipping_service, ''), 80),
         tok,
         array(select distinct (value->>'id')::bigint from jsonb_array_elements(p_items))
    from jsonb_to_record(p_order) as r(
      customer_name text, phone text, address text, payment_method text, items jsonb,
      subtotal numeric, shipping numeric, handling numeric, total numeric, shipping_service text)
  returning id into new_id;

  -- Lock products in id order so overlapping checkouts can't deadlock.
  for item in select value from jsonb_array_elements(p_items) order by (value->>'id')::bigint loop
    qty := (item->>'quantity')::int;
    if qty is null or qty < 1 or qty > 100 then
      raise exception 'invalid quantity';
    end if;
    perform 1 from public.julis_products where id = (item->>'id')::bigint;
    if not found then
      raise exception 'out of stock' using errcode = 'P0001';
    end if;
    update public.julis_products
       set stock_quantity = stock_quantity - qty
     where id = (item->>'id')::bigint
       and track_stock is distinct from false
       and coalesce(stock_quantity, 0) >= qty;
    if not found and exists (
      select 1 from public.julis_products
       where id = (item->>'id')::bigint and track_stock is distinct from false
    ) then
      raise exception 'out of stock' using errcode = 'P0001';
    end if;
  end loop;

  return jsonb_build_object('id', new_id, 'token', tok);
end;
$$;

-- Returns the order once (the token is cleared), with low_stock listing the
-- ordered items that are now at or below their low-stock level (0 = sold out).
create or replace function public.julis_order_for_email(p_id bigint, p_token text)
returns jsonb
language plpgsql volatile security definer set search_path = public
as $$
declare
  o public.julis_orders;
begin
  update public.julis_orders
     set email_token = null
   where id = p_id and email_token is not null and email_token = p_token
  returning * into o;
  if o.id is null then
    return null;
  end if;
  return jsonb_build_object(
    'id', o.id, 'created_at', o.created_at, 'customer_name', o.customer_name,
    'phone', o.phone, 'address', o.address, 'payment_method', o.payment_method,
    'items', o.items, 'subtotal', o.subtotal, 'shipping', o.shipping,
    'handling', o.handling, 'total', o.total, 'shipping_service', o.shipping_service,
    'low_stock', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.name, 'left', greatest(coalesce(p.stock_quantity, 0), 0))
                       order by p.stock_quantity, p.name)
        from public.julis_products p
       where p.id = any(o.item_ids)
         and p.track_stock is distinct from false
         and coalesce(p.stock_quantity, 0) <= coalesce(nullif(p.low_stock_threshold, 0), 3)
    ), '[]'::jsonb));
end;
$$;

revoke all on function public.julis_place_order(jsonb, jsonb) from public;
revoke all on function public.julis_order_for_email(bigint, text) from public;
revoke all on function public.julis_order_for_email(bigint, text) from anon, authenticated;
grant execute on function public.julis_place_order(jsonb, jsonb) to anon, authenticated;
grant execute on function public.julis_order_for_email(bigint, text) to service_role;
