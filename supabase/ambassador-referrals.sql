begin;

create table if not exists public.campus_ambassador_referrals (
    id uuid primary key default gen_random_uuid(),
    ambassador_application_id uuid not null
        references public.campus_ambassador_applications(id) on delete cascade,
    referred_user_id uuid not null
        references auth.users(id) on delete cascade,
    created_at timestamptz not null default now(),
    constraint campus_ambassador_referrals_unique_referred_user
        unique (referred_user_id)
);

create index if not exists campus_ambassador_referrals_application_created_idx
    on public.campus_ambassador_referrals (ambassador_application_id, created_at desc);

alter table public.campus_ambassador_referrals enable row level security;
revoke all on public.campus_ambassador_referrals from public, anon, authenticated;

create or replace function public.capture_campus_ambassador_referral()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if lower(coalesce(
        new.raw_user_meta_data ->> 'account_type',
        new.raw_user_meta_data ->> 'role',
        ''
    )) <> 'student' then
        return new;
    end if;

    insert into public.campus_ambassador_referrals (
        ambassador_application_id,
        referred_user_id
    )
    select
        application.id,
        new.id
    from public.campus_ambassador_applications as application
    where application.status = 'approved'
      and application.student_id <> new.id
      and upper(application.ambassador_code) =
          upper(btrim(new.raw_user_meta_data ->> 'ambassador_code'))
    on conflict (referred_user_id) do nothing;

    return new;
end;
$$;

alter function public.capture_campus_ambassador_referral() owner to postgres;
revoke all on function public.capture_campus_ambassador_referral() from public, anon, authenticated;

drop trigger if exists capture_campus_ambassador_referral on auth.users;
create trigger capture_campus_ambassador_referral
after insert on auth.users
for each row
execute function public.capture_campus_ambassador_referral();

create or replace function public.get_campus_ambassador_dashboard()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    application_id uuid;
    ambassador_code text;
    referral_count integer;
    recent_referrals jsonb;
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'An active campus ambassador account is required.';
    end if;

    select application.id, application.ambassador_code
    into application_id, ambassador_code
    from public.campus_ambassador_applications as application
    where application.student_id = current_user_id
      and application.status = 'approved'
      and application.ambassador_code is not null;

    if not found then
        raise exception 'An approved campus ambassador account is required.';
    end if;

    select count(*)::integer
    into referral_count
    from public.campus_ambassador_referrals as referral
    where referral.ambassador_application_id = application_id;

    select coalesce(
        jsonb_agg(
            jsonb_build_object('created_at', recent.created_at)
            order by recent.created_at desc
        ),
        '[]'::jsonb
    )
    into recent_referrals
    from (
        select referral.created_at
        from public.campus_ambassador_referrals as referral
        where referral.ambassador_application_id = application_id
        order by referral.created_at desc
        limit 10
    ) as recent;

    return jsonb_build_object(
        'ambassador_code', ambassador_code,
        'total_referrals', referral_count,
        'recent_referrals', recent_referrals
    );
end;
$$;

alter function public.get_campus_ambassador_dashboard() owner to postgres;
revoke all on function public.get_campus_ambassador_dashboard() from public, anon;
grant execute on function public.get_campus_ambassador_dashboard() to authenticated;

commit;
