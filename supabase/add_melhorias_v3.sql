-- =====================================================================
-- Gizona Doces — Melhorias v3
--  • Pedidos: ADICIONAIS (lista discriminada, só no painel)
--  • Delivery: promoção individual por produto + segunda foto no catálogo do site
--  • Precificação: custos adicionais manuais
-- Idempotente e não destrutivo (pode rodar mais de uma vez). Nenhum dado é apagado.
-- =====================================================================

-- 1) PEDIDOS — adicionais (cada um com descrição e valor). total = produtos + adicionais − desconto.
alter table public.orders add column if not exists extras jsonb not null default '[]'::jsonb;

-- 2) DELIVERY — promoção (o preço original NUNCA é alterado)
alter table public.products add column if not exists promo_active boolean not null default false;
alter table public.products add column if not exists promo_price numeric(10,2);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'products_promo_valid_chk') then
    alter table public.products add constraint products_promo_valid_chk
      check (promo_price is null or promo_price > 0) not valid;
    alter table public.products add constraint products_promo_active_chk
      check (not promo_active or (promo_price is not null and promo_price < price)) not valid;
  end if;
end $$;
-- (not valid = vale para qualquer gravação nova; nenhum produto atual é reprovado)

-- 3) DELIVERY — catálogo do site agora devolve a 2ª foto e a promoção
drop function if exists public.delivery_catalog();
create or replace function public.delivery_catalog()
returns table (id uuid, name text, price numeric, description text, image_url text, image_scale numeric,
               image_position_x numeric, image_position_y numeric, stock integer, sold_total integer, best_seller boolean,
               image_url_2 text, image2_scale numeric, image2_position_x numeric, image2_position_y numeric, promo_price numeric)
language sql stable security definer set search_path to 'public' as $$
  with sold as (
    select ds.product_id, sum(ds.quantity)::integer as q
    from public.delivery_sales ds
    left join public.orders o on o.id = ds.order_id
    where o.id is null or o.status <> 'cancelled'
    group by ds.product_id
  ), ranked as (
    select product_id, q, row_number() over (order by q desc) as rk from sold where q > 0
  )
  select p.id, p.name, p.price, p.description, p.image_url,
         p.image_scale, p.image_position_x, p.image_position_y,
         greatest(public.delivery_stock_of(p.id), 0)::integer,
         coalesce(r.q, 0)::integer,
         (r.rk is not null and r.rk <= 3),
         nullif(p.image_url_2, ''), p.image2_scale, p.image2_position_x, p.image2_position_y,
         case when p.promo_active and p.promo_price is not null and p.promo_price < p.price then p.promo_price end
  from public.products p
  left join ranked r on r.product_id = p.id
  where p.category = 'delivery' and p.active = true
    and exists (select 1 from public.delivery_settings s where s.id = 1 and s.delivery_open)
  order by p.sort_order, p.name;
$$;
grant execute on function public.delivery_catalog() to anon, authenticated;

-- 4) PRECIFICAÇÃO — custos adicionais manuais (somados ao custo da composição)
create table if not exists public.pricing_extra_costs (
  id uuid primary key default gen_random_uuid(),
  pricing_id uuid not null references public.pricings(id) on delete cascade,
  description text not null,
  amount numeric(10,2) not null check (amount >= 0),
  created_at timestamptz not null default now()
);
create index if not exists idx_pricing_extra_costs_pricing on public.pricing_extra_costs(pricing_id);
alter table public.pricing_extra_costs enable row level security;
drop policy if exists "admin acesso total pricing_extra_costs" on public.pricing_extra_costs;
create policy "admin acesso total pricing_extra_costs" on public.pricing_extra_costs
  for all using (public.is_admin()) with check (public.is_admin());

notify pgrst, 'reload schema';
