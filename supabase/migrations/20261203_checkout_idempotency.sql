
-- Serialize checkout attempts by idempotency key.
-- This migration has not been applied to production.

create or replace function public.checkout_cart(
  p_cart_id uuid,
  p_idempotency_key uuid,
  p_customer_name text,
  p_customer_email text,
  p_ship_line1 text,
  p_ship_line2 text,
  p_ship_city text,
  p_ship_region text,
  p_ship_postal_code text,
  p_ship_country text
) returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_existing public.orders%rowtype;
  v_order_id uuid;
  v_subtotal integer;
begin
  -- Serialize retries sharing the same key.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_idempotency_key::text, 0)
  );

  select * into v_existing
  from public.orders
  where idempotency_key = p_idempotency_key;

  if found then
    if v_existing.cart_id is distinct from p_cart_id
       or v_existing.customer_name is distinct from p_customer_name
       or v_existing.customer_email is distinct from p_customer_email
       or v_existing.ship_line1 is distinct from p_ship_line1
       or v_existing.ship_line2 is distinct from coalesce(p_ship_line2, '')
       or v_existing.ship_city is distinct from p_ship_city
       or v_existing.ship_region is distinct from p_ship_region
       or v_existing.ship_postal_code is distinct from p_ship_postal_code
       or v_existing.ship_country is distinct from upper(p_ship_country)
    then
      raise exception 'IDEMPOTENCY_CONFLICT'
        using errcode = 'ZX001';
    end if;

    return v_existing.id;
  end if;

  -- Lock the cart so independent checkout keys cannot
  -- simultaneously convert the same cart to two orders.
  perform 1 from public.carts
  where id = p_cart_id
  for update;

  if not found then
    raise exception 'CART_NOT_FOUND'
      using errcode = 'ZX002';
  end if;

  if not exists (
    select 1 from public.cart_lines where cart_id = p_cart_id
  ) then
    raise exception 'CART_EMPTY' using errcode = 'P0001';
  end if;

  if exists (
    select 1
    from public.cart_lines cl
    join public.products p on p.id = cl.product_id
    where cl.cart_id = p_cart_id and p.in_stock = false
  ) then
    raise exception 'OUT_OF_STOCK' using errcode = 'P0002';
  end if;

  select coalesce(sum(p.price_cents * cl.quantity), 0)
  into v_subtotal
  from public.cart_lines cl
  join public.products p on p.id = cl.product_id
  where cl.cart_id = p_cart_id;

  insert into public.orders (
    cart_id, idempotency_key, customer_name, customer_email,
    ship_line1, ship_line2, ship_city, ship_region,
    ship_postal_code, ship_country, subtotal_cents
  ) values (
    p_cart_id, p_idempotency_key, p_customer_name, p_customer_email,
    p_ship_line1, coalesce(p_ship_line2, ''),
    p_ship_city, p_ship_region, p_ship_postal_code,
    upper(p_ship_country), v_subtotal
  )
  returning id into v_order_id;

  insert into public.order_lines (
    order_id, product_id, name, unit_price_cents,
    quantity, line_total_cents
  )
  select
    v_order_id, p.id, p.name, p.price_cents,
    cl.quantity, p.price_cents * cl.quantity
  from public.cart_lines cl
  join public.products p on p.id = cl.product_id
  where cl.cart_id = p_cart_id;

  delete from public.cart_lines where cart_id = p_cart_id;

  return v_order_id;
end;
$$;


-- Restrict direct execution of the checkout RPC.
revoke execute on function public.checkout_cart(
  uuid, uuid, text, text, text, text, text, text, text, text
) from public, anon, authenticated;

grant execute on function public.checkout_cart(
  uuid, uuid, text, text, text, text, text, text, text, text
) to service_role;