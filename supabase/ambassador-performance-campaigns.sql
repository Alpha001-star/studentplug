begin;

alter table public.campus_ambassador_referrals
    add column if not exists status text not null default 'pending';

alter table public.campus_ambassador_referrals
    drop constraint if exists campus_ambassador_referrals_status_check;
alter table public.campus_ambassador_referrals
    add constraint campus_ambassador_referrals_status_check
    check (status in ('pending', 'qualified'));

update public.campus_ambassador_referrals as referral
set status = 'qualified'
from auth.users as referred_user
where referred_user.id = referral.referred_user_id
  and referred_user.email_confirmed_at is not null
  and referral.status = 'pending';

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
        referred_user_id,
        status
    )
    select
        application.id,
        new.id,
        case when new.email_confirmed_at is null then 'pending' else 'qualified' end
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

create or replace function public.qualify_campus_ambassador_referral()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.email_confirmed_at is not null
       and (old.email_confirmed_at is null or old.email_confirmed_at is distinct from new.email_confirmed_at) then
        update public.campus_ambassador_referrals
        set status = 'qualified'
        where referred_user_id = new.id
          and status = 'pending';
    end if;
    return new;
end;
$$;

alter function public.qualify_campus_ambassador_referral() owner to postgres;
revoke all on function public.qualify_campus_ambassador_referral() from public, anon, authenticated;

drop trigger if exists qualify_campus_ambassador_referral on auth.users;
create trigger qualify_campus_ambassador_referral
after update of email_confirmed_at on auth.users
for each row
execute function public.qualify_campus_ambassador_referral();

create or replace function public.admin_get_ambassador_performance()
returns table (
    ambassador_id uuid,
    ambassador_name text,
    ambassador_email text,
    institution text,
    ambassador_code text,
    ambassador_status text,
    total_referrals bigint,
    pending_referrals bigint,
    qualified_referrals bigint,
    rewarded_referrals bigint,
    rejected_referrals bigint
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
        application.student_id,
        coalesce(profile.full_name, 'StudentPlug Ambassador'),
        coalesce(auth_user.email, ''),
        application.university,
        application.ambassador_code,
        case application.status
            when 'approved' then 'active'
            when 'suspended' then 'suspended'
            else 'inactive'
        end,
        count(referral.id)::bigint,
        count(referral.id) filter (where referral.status = 'pending')::bigint,
        count(referral.id) filter (where referral.status = 'qualified')::bigint,
        0::bigint,
        0::bigint
    from public.campus_ambassador_applications as application
    join public.profiles as profile
      on profile.id = application.student_id
    join auth.users as auth_user
      on auth_user.id = application.student_id
    left join public.campus_ambassador_referrals as referral
      on referral.ambassador_application_id = application.id
    where application.status in ('approved', 'suspended')
      and application.ambassador_code is not null
    group by
        application.id,
        application.student_id,
        profile.full_name,
        auth_user.email,
        application.university,
        application.ambassador_code,
        application.status
    order by
        count(referral.id) filter (where referral.status = 'qualified') desc,
        count(referral.id) desc,
        application.university,
        application.ambassador_code;
end;
$$;

alter function public.admin_get_ambassador_performance() owner to postgres;
revoke all on function public.admin_get_ambassador_performance() from public, anon;
grant execute on function public.admin_get_ambassador_performance() to authenticated;

create or replace function public.admin_get_ambassador_university_stats()
returns table (
    institution text,
    total_ambassadors bigint,
    active_ambassadors bigint,
    total_referrals bigint,
    qualified_referrals bigint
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
        application.university,
        count(distinct application.id)::bigint,
        count(distinct application.id) filter (where application.status = 'approved')::bigint,
        count(referral.id)::bigint,
        count(referral.id) filter (where referral.status = 'qualified')::bigint
    from public.campus_ambassador_applications as application
    left join public.campus_ambassador_referrals as referral
      on referral.ambassador_application_id = application.id
    where application.status in ('approved', 'suspended')
      and application.ambassador_code is not null
    group by application.university
    order by count(referral.id) filter (where referral.status = 'qualified') desc,
             application.university;
end;
$$;

alter function public.admin_get_ambassador_university_stats() owner to postgres;
revoke all on function public.admin_get_ambassador_university_stats() from public, anon;
grant execute on function public.admin_get_ambassador_university_stats() to authenticated;

create table if not exists public.ambassador_campaigns (
    id uuid primary key default gen_random_uuid(),
    title text not null check (length(btrim(title)) between 3 and 160),
    description text check (description is null or length(description) <= 2000),
    campaign_type text not null
        check (campaign_type in ('general', 'university', 'monthly', 'competition')),
    target_referrals integer not null check (target_referrals > 0),
    points_per_referral integer not null default 0 check (points_per_referral >= 0),
    start_date timestamptz not null,
    end_date timestamptz not null,
    first_prize text,
    second_prize text,
    third_prize text,
    status text not null default 'draft'
        check (status in ('draft', 'active', 'completed', 'cancelled')),
    created_by uuid not null references auth.users(id) on delete restrict,
    created_at timestamptz not null default now(),
    constraint ambassador_campaign_dates_valid check (end_date > start_date)
);

create index if not exists ambassador_campaign_status_dates_idx
    on public.ambassador_campaigns (status, start_date, end_date);

alter table public.ambassador_campaigns enable row level security;
revoke all on public.ambassador_campaigns from public, anon, authenticated;
grant select on public.ambassador_campaigns to authenticated;

drop policy if exists "Admins can view ambassador campaigns"
    on public.ambassador_campaigns;
create policy "Admins can view ambassador campaigns"
on public.ambassador_campaigns
for select
to authenticated
using ((select public.is_current_user_admin()));

create table if not exists public.ambassador_campaign_participants (
    id uuid primary key default gen_random_uuid(),
    campaign_id uuid not null
        references public.ambassador_campaigns(id) on delete cascade,
    ambassador_application_id uuid not null
        references public.campus_ambassador_applications(id) on delete cascade,
    joined_at timestamptz not null default now(),
    constraint ambassador_campaign_participants_unique
        unique (campaign_id, ambassador_application_id)
);

create index if not exists ambassador_campaign_participants_campaign_idx
    on public.ambassador_campaign_participants (campaign_id);

alter table public.ambassador_campaign_participants enable row level security;
revoke all on public.ambassador_campaign_participants from public, anon, authenticated;
grant select on public.ambassador_campaign_participants to authenticated;

drop policy if exists "Admins can view ambassador campaign participants"
    on public.ambassador_campaign_participants;
create policy "Admins can view ambassador campaign participants"
on public.ambassador_campaign_participants
for select
to authenticated
using ((select public.is_current_user_admin()));

create or replace function public.record_ambassador_campaign_participation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.ambassador_campaign_participants (
        campaign_id,
        ambassador_application_id
    )
    select campaign.id, new.ambassador_application_id
    from public.ambassador_campaigns as campaign
    where campaign.status = 'active'
      and new.created_at >= campaign.start_date
      and new.created_at <= campaign.end_date
    on conflict (campaign_id, ambassador_application_id) do nothing;

    return new;
end;
$$;

alter function public.record_ambassador_campaign_participation() owner to postgres;
revoke all on function public.record_ambassador_campaign_participation() from public, anon, authenticated;

drop trigger if exists record_ambassador_campaign_participation
    on public.campus_ambassador_referrals;
create trigger record_ambassador_campaign_participation
after insert on public.campus_ambassador_referrals
for each row
execute function public.record_ambassador_campaign_participation();

create or replace function public.admin_create_ambassador_campaign(
    p_title text,
    p_description text,
    p_campaign_type text,
    p_target_referrals integer,
    p_points_per_referral integer,
    p_start_date timestamptz,
    p_end_date timestamptz,
    p_first_prize text,
    p_second_prize text,
    p_third_prize text,
    p_status text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    campaign_id uuid;
    normalized_title text := nullif(btrim(p_title), '');
    normalized_description text := nullif(btrim(p_description), '');
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if normalized_title is null or length(normalized_title) > 160 then
        raise exception 'Campaign title must be between 3 and 160 characters.';
    end if;
    if length(normalized_title) < 3 then
        raise exception 'Campaign title must be between 3 and 160 characters.';
    end if;
    if normalized_description is not null and length(normalized_description) > 2000 then
        raise exception 'Campaign description must be 2000 characters or fewer.';
    end if;
    if p_campaign_type is null
       or p_campaign_type not in ('general', 'university', 'monthly', 'competition') then
        raise exception 'Choose a valid campaign type.';
    end if;
    if p_target_referrals is null or p_target_referrals < 1 then
        raise exception 'Referral target must be at least one.';
    end if;
    if p_points_per_referral is null or p_points_per_referral < 0 then
        raise exception 'Points per qualified referral cannot be negative.';
    end if;
    if p_start_date is null or p_end_date is null or p_end_date <= p_start_date then
        raise exception 'Campaign end date must be later than its start date.';
    end if;
    if p_status is null or p_status not in ('draft', 'active') then
        raise exception 'Campaign status must be draft or active.';
    end if;
    if length(coalesce(p_first_prize, '')) > 250
       or length(coalesce(p_second_prize, '')) > 250
       or length(coalesce(p_third_prize, '')) > 250 then
        raise exception 'Prize descriptions must be 250 characters or fewer.';
    end if;

    insert into public.ambassador_campaigns (
        title,
        description,
        campaign_type,
        target_referrals,
        points_per_referral,
        start_date,
        end_date,
        first_prize,
        second_prize,
        third_prize,
        status,
        created_by
    )
    values (
        normalized_title,
        normalized_description,
        p_campaign_type,
        p_target_referrals,
        p_points_per_referral,
        p_start_date,
        p_end_date,
        nullif(btrim(p_first_prize), ''),
        nullif(btrim(p_second_prize), ''),
        nullif(btrim(p_third_prize), ''),
        p_status,
        (select auth.uid())
    )
    returning id into campaign_id;

    if p_status = 'active' then
        insert into public.ambassador_campaign_participants (
            campaign_id,
            ambassador_application_id
        )
        select campaign_id, referral.ambassador_application_id
        from public.campus_ambassador_referrals as referral
        where referral.created_at >= p_start_date
          and referral.created_at <= p_end_date
        on conflict (campaign_id, ambassador_application_id) do nothing;
    end if;

    return campaign_id;
end;
$$;

alter function public.admin_create_ambassador_campaign(
    text, text, text, integer, integer, timestamptz, timestamptz,
    text, text, text, text
) owner to postgres;
revoke all on function public.admin_create_ambassador_campaign(
    text, text, text, integer, integer, timestamptz, timestamptz,
    text, text, text, text
) from public, anon;
grant execute on function public.admin_create_ambassador_campaign(
    text, text, text, integer, integer, timestamptz, timestamptz,
    text, text, text, text
) to authenticated;

create or replace function public.admin_update_ambassador_campaign_status(
    p_campaign_id uuid,
    p_status text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    campaign_row public.ambassador_campaigns%rowtype;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if p_status is null or p_status not in ('active', 'completed') then
        raise exception 'Choose active or completed.';
    end if;

    select *
    into campaign_row
    from public.ambassador_campaigns
    where id = p_campaign_id
    for update;

    if not found then
        raise exception 'Campaign was not found.';
    end if;
    if campaign_row.status = p_status then
        return true;
    end if;
    if not (
        (campaign_row.status = 'draft' and p_status = 'active')
        or (campaign_row.status = 'active' and p_status = 'completed')
    ) then
        raise exception 'This campaign cannot be moved to that status.';
    end if;

    update public.ambassador_campaigns
    set status = p_status
    where id = p_campaign_id;

    if p_status = 'active' then
        insert into public.ambassador_campaign_participants (
            campaign_id,
            ambassador_application_id
        )
        select p_campaign_id, referral.ambassador_application_id
        from public.campus_ambassador_referrals as referral
        where referral.created_at >= campaign_row.start_date
          and referral.created_at <= campaign_row.end_date
        on conflict (campaign_id, ambassador_application_id) do nothing;
    end if;

    return true;
end;
$$;

alter function public.admin_update_ambassador_campaign_status(uuid, text) owner to postgres;
revoke all on function public.admin_update_ambassador_campaign_status(uuid, text) from public, anon;
grant execute on function public.admin_update_ambassador_campaign_status(uuid, text) to authenticated;

create or replace function public.admin_get_ambassador_campaigns()
returns table (
    id uuid,
    title text,
    description text,
    campaign_type text,
    target_referrals integer,
    points_per_referral integer,
    start_date timestamptz,
    end_date timestamptz,
    first_prize text,
    second_prize text,
    third_prize text,
    status text,
    created_at timestamptz,
    participant_count bigint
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
        campaign.id,
        campaign.title,
        campaign.description,
        campaign.campaign_type,
        campaign.target_referrals,
        campaign.points_per_referral,
        campaign.start_date,
        campaign.end_date,
        campaign.first_prize,
        campaign.second_prize,
        campaign.third_prize,
        campaign.status,
        campaign.created_at,
        (
            select count(*)::bigint
            from public.ambassador_campaign_participants as participant
            where participant.campaign_id = campaign.id
        )
    from public.ambassador_campaigns as campaign
    order by campaign.created_at desc;
end;
$$;

alter function public.admin_get_ambassador_campaigns() owner to postgres;
revoke all on function public.admin_get_ambassador_campaigns() from public, anon;
grant execute on function public.admin_get_ambassador_campaigns() to authenticated;

create or replace function public.get_active_ambassador_campaigns()
returns table (
    id uuid,
    title text,
    description text,
    campaign_type text,
    target_referrals integer,
    points_per_referral integer,
    start_date timestamptz,
    end_date timestamptz,
    first_prize text,
    second_prize text,
    third_prize text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'An active account is required to view campaigns.';
    end if;
    if not exists (
        select 1
        from public.campus_ambassador_applications as application
        where application.student_id = current_user_id
          and application.status = 'approved'
    ) then
        raise exception 'An approved campus ambassador account is required.';
    end if;

    return query
    select
        campaign.id,
        campaign.title,
        campaign.description,
        campaign.campaign_type,
        campaign.target_referrals,
        campaign.points_per_referral,
        campaign.start_date,
        campaign.end_date,
        campaign.first_prize,
        campaign.second_prize,
        campaign.third_prize
    from public.ambassador_campaigns as campaign
    where campaign.status = 'active'
      and campaign.start_date <= now()
      and campaign.end_date >= now()
    order by campaign.start_date desc;
end;
$$;

alter function public.get_active_ambassador_campaigns() owner to postgres;
revoke all on function public.get_active_ambassador_campaigns() from public, anon;
grant execute on function public.get_active_ambassador_campaigns() to authenticated;

create or replace function public.get_my_ambassador_campaign_stats()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    application_id uuid;
    qualified_count bigint;
    campaign_points bigint;
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'An active account is required to view campaign statistics.';
    end if;

    select application.id
    into application_id
    from public.campus_ambassador_applications as application
    where application.student_id = current_user_id
      and application.status = 'approved';

    if not found then
        raise exception 'An approved campus ambassador account is required.';
    end if;

    select count(*)::bigint
    into qualified_count
    from public.campus_ambassador_referrals as referral
    where referral.ambassador_application_id = application_id
      and referral.status = 'qualified';

    select coalesce(sum(
        (
            select count(*)::bigint
            from public.campus_ambassador_referrals as referral
            where referral.ambassador_application_id = application_id
              and referral.status = 'qualified'
              and referral.created_at >= campaign.start_date
              and referral.created_at <= campaign.end_date
        ) * campaign.points_per_referral::bigint
    ), 0)::bigint
    into campaign_points
    from public.ambassador_campaigns as campaign
    where campaign.status in ('active', 'completed');

    return jsonb_build_object(
        'qualified_referrals', qualified_count,
        'campaign_points', campaign_points
    );
end;
$$;

alter function public.get_my_ambassador_campaign_stats() owner to postgres;
revoke all on function public.get_my_ambassador_campaign_stats() from public, anon;
grant execute on function public.get_my_ambassador_campaign_stats() to authenticated;

create or replace function public.get_ambassador_campaign_leaderboard(p_campaign_id uuid)
returns table (
    rank_position bigint,
    ambassador_code text,
    institution text,
    total_referrals bigint,
    qualified_referrals bigint,
    points_earned bigint,
    target_referrals integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    campaign_row public.ambassador_campaigns%rowtype;
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'An active account is required to view campaign rankings.';
    end if;

    select *
    into campaign_row
    from public.ambassador_campaigns as campaign
    where campaign.id = p_campaign_id
      and (
          campaign.status in ('active', 'completed')
          or public.is_current_user_admin()
      );

    if not found then
        raise exception 'Campaign was not found or is not available.';
    end if;

    return query
    with performance as (
        select
            application.ambassador_code,
            application.university as institution,
            count(referral.id)::bigint as total_referrals,
            count(referral.id) filter (where referral.status = 'qualified')::bigint
                as qualified_referrals
        from public.campus_ambassador_applications as application
        join public.campus_ambassador_referrals as referral
          on referral.ambassador_application_id = application.id
        where application.status in ('approved', 'suspended')
          and referral.created_at >= campaign_row.start_date
          and referral.created_at <= campaign_row.end_date
        group by application.id, application.ambassador_code, application.university
    )
    select
        row_number() over (
            order by performance.qualified_referrals desc,
                     performance.total_referrals desc,
                     performance.institution,
                     performance.ambassador_code
        )::bigint,
        performance.ambassador_code,
        performance.institution,
        performance.total_referrals,
        performance.qualified_referrals,
        performance.qualified_referrals * campaign_row.points_per_referral::bigint,
        campaign_row.target_referrals
    from performance
    order by performance.qualified_referrals desc,
             performance.total_referrals desc,
             performance.university,
             performance.ambassador_code;
end;
$$;

alter function public.get_ambassador_campaign_leaderboard(uuid) owner to postgres;
revoke all on function public.get_ambassador_campaign_leaderboard(uuid) from public, anon;
grant execute on function public.get_ambassador_campaign_leaderboard(uuid) to authenticated;

commit;
