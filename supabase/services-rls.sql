-- Create the services marketplace tables, safe seller profile view, and access policies.

create table if not exists public.services (
    id uuid primary key default gen_random_uuid(),
    seller_id uuid not null references auth.users(id) on delete cascade,
    title text not null,
    category text not null,
    description text not null,
    price numeric(12, 2) not null check (price >= 100),
    delivery_days integer not null check (delivery_days between 1 and 90),
    revisions integer not null default 1 check (revisions between 0 and 5),
    status text not null default 'active'
        check (status in ('active', 'paused', 'removed')),
    created_at timestamptz not null default now()
);

alter table public.services
    add column if not exists revisions integer not null default 1
    check (revisions between 0 and 5);

alter table public.services
    drop constraint if exists services_status_check;

alter table public.services
    add constraint services_status_check
    check (status in ('active', 'paused', 'removed'));

create table if not exists public.service_orders (
    id uuid primary key default gen_random_uuid(),
    service_id uuid not null references public.services(id) on delete restrict,
    buyer_id uuid not null references auth.users(id) on delete cascade,
    seller_id uuid not null references auth.users(id) on delete cascade,
    price numeric(12, 2) not null check (price >= 100),
    requirements text not null,
    status text not null default 'pending'
        check (status in ('pending', 'in_progress', 'submitted', 'revision_requested', 'completed', 'cancelled')),
    revisions_allowed integer not null default 0
        check (revisions_allowed between 0 and 5),
    revisions_used integer not null default 0
        check (revisions_used between 0 and 5),
    revision_request text,
    constraint service_orders_revision_count_check
        check (revisions_used <= revisions_allowed),
    constraint service_orders_revision_request_length
        check (revision_request is null or length(btrim(revision_request)) between 3 and 2000),
    created_at timestamptz not null default now()
);

create index if not exists services_seller_id_idx
    on public.services (seller_id);

create index if not exists service_orders_buyer_id_idx
    on public.service_orders (buyer_id);

create index if not exists service_orders_seller_id_idx
    on public.service_orders (seller_id);

alter table public.services enable row level security;
alter table public.service_orders enable row level security;

revoke all on public.services from anon, authenticated;
grant select, insert on public.services to authenticated;
grant update (
    title,
    category,
    description,
    price,
    delivery_days,
    revisions,
    status
) on public.services to authenticated;

revoke all on public.service_orders from anon, authenticated;
grant select, insert on public.service_orders to authenticated;
grant update (status) on public.service_orders to authenticated;

drop policy if exists "Anyone can view active services" on public.services;
create policy "Anyone can view active services"
on public.services
for select
to authenticated
using (status = 'active' or seller_id = (select auth.uid()));

drop policy if exists "Sellers can publish their own services" on public.services;
create policy "Sellers can publish their own services"
on public.services
for insert
to authenticated
with check (seller_id = (select auth.uid()));

drop policy if exists "Sellers can update their own services" on public.services;
create policy "Sellers can update their own services"
on public.services
for update
to authenticated
using (seller_id = (select auth.uid()))
with check (seller_id = (select auth.uid()));

drop policy if exists "Buyers and sellers can view their orders" on public.service_orders;
create policy "Buyers and sellers can view their orders"
on public.service_orders
for select
to authenticated
using (
    buyer_id = (select auth.uid())
    or seller_id = (select auth.uid())
);

drop policy if exists "Buyers can place orders for active services" on public.service_orders;
create policy "Buyers can place orders for active services"
on public.service_orders
for insert
to authenticated
with check (
    buyer_id = (select auth.uid())
    and buyer_id <> seller_id
    and status = 'pending'
    and exists (
        select 1
        from public.services as service
        where service.id = service_orders.service_id
          and service.seller_id = service_orders.seller_id
          and service.status = 'active'
          and service.price = service_orders.price
          and service.revisions = service_orders.revisions_allowed
    )
);

drop policy if exists "Buyers and sellers can update their orders" on public.service_orders;
create policy "Buyers and sellers can update their orders"
on public.service_orders
for update
to authenticated
using (
    buyer_id = (select auth.uid())
    or seller_id = (select auth.uid())
)
with check (
    buyer_id = (select auth.uid())
    or seller_id = (select auth.uid())
);

create or replace function public.validate_service_order_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if (select auth.uid()) = old.seller_id then
        if old.status = 'pending' and new.status in ('in_progress', 'cancelled') then
            return new;
        end if;

        if old.status = 'in_progress' and new.status = 'completed' then
            return new;
        end if;
    elsif (select auth.uid()) = old.buyer_id
        and old.status = 'pending'
        and new.status = 'cancelled' then
        return new;
    end if;

    raise exception 'You are not allowed to make this order status change.';
end;
$$;

alter function public.validate_service_order_status_change() owner to postgres;
revoke all on function public.validate_service_order_status_change() from public;

drop trigger if exists validate_service_order_status_change
on public.service_orders;

create trigger validate_service_order_status_change
before update of status on public.service_orders
for each row
execute function public.validate_service_order_status_change();

create or replace view public.service_seller_profiles
with (security_barrier = true)
as
select
    profile.id,
    profile.full_name,
    profile.university,
    profile.profile_image_url
from public.profiles as profile
where exists (
    select 1
    from public.services as service
    where service.seller_id = profile.id
      and service.status = 'active'
);

revoke all on public.service_seller_profiles from public, anon;
grant select on public.service_seller_profiles to authenticated;
