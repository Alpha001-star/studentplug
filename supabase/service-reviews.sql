begin;

create table if not exists public.service_reviews (
    id uuid primary key default gen_random_uuid(),
    order_id uuid not null unique
        references public.service_orders(id) on delete cascade,
    buyer_id uuid not null references auth.users(id) on delete cascade,
    seller_id uuid not null references auth.users(id) on delete cascade,
    service_id uuid not null references public.services(id) on delete restrict,
    rating integer not null check (rating between 1 and 5),
    review text not null
        check (length(btrim(review)) between 5 and 2000),
    status text not null default 'published'
        check (status in ('published', 'hidden')),
    created_at timestamptz not null default now()
);

create index if not exists service_reviews_seller_status_created_idx
    on public.service_reviews (seller_id, status, created_at desc);

alter table public.service_reviews enable row level security;

revoke all on public.service_reviews from public, anon, authenticated;
grant select, insert on public.service_reviews to authenticated;

drop policy if exists "Order parties can view published reviews"
    on public.service_reviews;
create policy "Order parties can view published reviews"
on public.service_reviews
for select
to authenticated
using (
    buyer_id = (select auth.uid())
    or (
        seller_id = (select auth.uid())
        and status = 'published'
    )
);

drop policy if exists "Buyers can review completed paid orders once"
    on public.service_reviews;
create policy "Buyers can review completed paid orders once"
on public.service_reviews
for insert
to authenticated
with check (
    buyer_id = (select auth.uid())
    and status = 'published'
    and exists (
        select 1
        from public.service_orders as service_order
        join public.service_order_payments as payment
          on payment.order_id = service_order.id
        where service_order.id = service_reviews.order_id
          and service_order.buyer_id = (select auth.uid())
          and service_order.seller_id = service_reviews.seller_id
          and service_order.service_id = service_reviews.service_id
          and service_order.status = 'completed'
          and payment.status = 'released'
    )
);

commit;
