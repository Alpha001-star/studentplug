begin;

do $$
begin
    if to_regclass('public.referrals') is null then
        raise exception 'Apply supabase/referrals.sql before supabase/admin-referrals.sql.';
    end if;
    if to_regclass('public.admin_audit_logs') is null
       or to_regprocedure('public.is_current_user_admin()') is null then
        raise exception 'Apply supabase/admin-dashboard-rls.sql and supabase/admin-management.sql before supabase/admin-referrals.sql.';
    end if;
end;
$$;

alter table public.referrals
    add column if not exists admin_note text,
    add column if not exists reviewed_at timestamptz,
    add column if not exists reviewed_by uuid references auth.users(id) on delete set null;

create or replace function public.admin_list_referrals()
returns table (
    id uuid,
    referrer_id uuid,
    referrer_name text,
    referrer_email text,
    referral_code text,
    referred_user_id uuid,
    referred_name text,
    referred_email text,
    status text,
    reward_amount_kobo bigint,
    created_at timestamptz,
    admin_note text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    return query
    select
        referral.id,
        referral.referrer_id,
        referrer.full_name::text,
        referrer.email::text,
        referrer.referral_code,
        referral.referred_user_id,
        referred.full_name::text,
        referred.email::text,
        referral.status,
        referral.reward_amount_kobo,
        referral.created_at,
        referral.admin_note
    from public.referrals as referral
    join public.profiles as referrer on referrer.id = referral.referrer_id
    join public.profiles as referred on referred.id = referral.referred_user_id
    order by referral.created_at desc;
end;
$$;

alter function public.admin_list_referrals() owner to postgres;
revoke all on function public.admin_list_referrals() from public, anon;
grant execute on function public.admin_list_referrals() to authenticated;

create or replace function public.admin_review_referral(
    p_referral_id uuid,
    p_decision text,
    p_admin_note text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    referral_row public.referrals%rowtype;
    normalized_note text := nullif(btrim(p_admin_note), '');
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_referral_id is null
       or p_decision is null
       or p_decision not in ('qualified', 'rejected') then
        raise exception 'Choose qualification or rejection.';
    end if;

    if length(coalesce(normalized_note, '')) > 1000 then
        raise exception 'The review note must be 1000 characters or fewer.';
    end if;

    select *
    into referral_row
    from public.referrals
    where id = p_referral_id
    for update;

    if not found then
        raise exception 'Referral was not found.';
    end if;

    if referral_row.status <> 'pending' then
        raise exception 'This referral has already been reviewed.';
    end if;

    update public.referrals
    set
        status = p_decision,
        admin_note = normalized_note,
        reviewed_at = now(),
        reviewed_by = (select auth.uid())
    where id = p_referral_id;

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'referral_reviewed',
        'referral',
        p_referral_id,
        jsonb_build_object(
            'decision', p_decision,
            'admin_note', normalized_note,
            'referrer_id', referral_row.referrer_id,
            'referred_user_id', referral_row.referred_user_id
        )
    );

    return p_decision;
end;
$$;

alter function public.admin_review_referral(uuid, text, text) owner to postgres;
revoke all on function public.admin_review_referral(uuid, text, text)
    from public, anon;
grant execute on function public.admin_review_referral(uuid, text, text)
    to authenticated;

commit;
