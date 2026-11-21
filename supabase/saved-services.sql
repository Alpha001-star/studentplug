begin;

create table if not exists public.saved_services (
    user_id uuid not null references auth.users(id) on delete cascade,
    service_id uuid not null references public.services(id) on delete cascade,
    created_at timestamptz not null default now(),
    primary key (user_id, service_id)
);

create index if not exists saved_services_service_id_idx
    on public.saved_services (service_id);

alter table public.saved_services enable row level security;

revoke all on public.saved_services from public, anon, authenticated;
grant select, insert, delete on public.saved_services to authenticated;

drop policy if exists "Users can view their saved services"
    on public.saved_services;
create policy "Users can view their saved services"
on public.saved_services
for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists "Users can save active services"
    on public.saved_services;
create policy "Users can save active services"
on public.saved_services
for insert
to authenticated
with check (
    user_id = (select auth.uid())
    and exists (
        select 1
        from public.services as service
        where service.id = saved_services.service_id
          and service.status = 'active'
          and service.seller_id <> (select auth.uid())
    )
);

drop policy if exists "Users can remove their saved services"
    on public.saved_services;
create policy "Users can remove their saved services"
on public.saved_services
for delete
to authenticated
using (user_id = (select auth.uid()));

commit;
