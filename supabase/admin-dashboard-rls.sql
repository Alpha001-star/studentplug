-- Allow the admin dashboard to read platform data without exposing service credentials.
-- Admins are identified by their protected profiles.role value.

alter table public.profiles
    drop constraint if exists profiles_role_check;

alter table public.profiles
    add constraint profiles_role_check
    check (role in ('student', 'employer', 'admin'));

drop policy if exists "Users can create their own profile" on public.profiles;
create policy "Users can create their own profile"
on public.profiles
for insert
to authenticated
with check (
    id = (select auth.uid())
    and role in ('student', 'employer')
);

create or replace function public.is_current_user_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.profiles
        where id = (select auth.uid())
          and role = 'admin'
    );
$$;

alter function public.is_current_user_admin() owner to postgres;
revoke all on function public.is_current_user_admin() from public, anon;
grant execute on function public.is_current_user_admin() to authenticated;

drop policy if exists "Admins can view all profiles" on public.profiles;
create policy "Admins can view all profiles"
on public.profiles
for select
to authenticated
using ((select public.is_current_user_admin()));

drop policy if exists "Admins can view all applications" on public.applications;
create policy "Admins can view all applications"
on public.applications
for select
to authenticated
using ((select public.is_current_user_admin()));

drop policy if exists "Admins can view all wallet transactions" on public.wallet_transactions;
create policy "Admins can view all wallet transactions"
on public.wallet_transactions
for select
to authenticated
using ((select public.is_current_user_admin()));

drop policy if exists "Admins can view all withdrawal requests" on public.withdrawal_requests;
create policy "Admins can view all withdrawal requests"
on public.withdrawal_requests
for select
to authenticated
using ((select public.is_current_user_admin()));
