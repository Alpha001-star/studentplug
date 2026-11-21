begin;

create or replace function public.is_user_suspended(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.account_restrictions as restriction
        where restriction.user_id = p_user_id
          and restriction.is_active
          and (
              restriction.suspended_until is null
              or restriction.suspended_until > now()
          )
    );
$$;

alter function public.is_user_suspended(uuid) owner to postgres;
revoke all on function public.is_user_suspended(uuid) from public, anon;
grant execute on function public.is_user_suspended(uuid) to authenticated;

commit;
