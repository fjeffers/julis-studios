-- Juli's Studios: place an order and take its items off the shelf in one
-- transaction. Stock only changes when an order row is created, a tracked item
-- can't be oversold, and a retry can't deduct the same order twice. Safe to re-run.
-- p_order: {customer_name, phone, address, payment_method, items, subtotal, shipping, handling, total}
-- p_items: [{"id": 3, "quantity": 2}, ...]
drop function if exists public.julis_decrement_stock(jsonb);

alter table public.julis_orders add column if not exists email_token text;
alter table public.julis_orders add column if not exists item_ids bigint[];
alter table public.julis_orders add column if not exists shipping_service text;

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
