
-- Grant the storefront backend access to required tables.
-- The service-role API key must remain server-side.

grant select, insert, update, delete
on table
  public.products,
  public.carts,
  public.cart_lines,
  public.orders,
  public.order_lines
to service_role;

grant usage, select
on all sequences in schema public
to service_role;
