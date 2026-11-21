begin;

create table if not exists public.review_reports (
    id uuid primary key default gen_random_uuid(),
    review_id uuid not null references public.service_reviews(id) on delete cascade,
    reported_by uuid not null references auth.users(id) on delete cascade,
    reason text not null
        check (length(btrim(reason)) between 3 and 200),
    description text
        check (description is null or length(description) <= 2000),
    status text not null default 'pending'
        check (status in ('pending', 'investigating', 'dismissed', 'action_taken')),
    admin_note text
        check (admin_note is null or length(admin_note) <= 2000),
    reviewed_by uuid references auth.users(id) on delete set null,
    reviewed_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint review_reports_one_report_per_user
        unique (review_id, reported_by)
);

create index if not exists review_reports_status_created_idx
    on public.review_reports (status, created_at desc);
create index if not exists review_reports_review_idx
    on public.review_reports (review_id);

alter table public.review_reports enable row level security;
revoke all on public.review_reports from public, anon, authenticated;
grant select, insert on public.review_reports to authenticated;

drop policy if exists "Users can report reviews"
    on public.review_reports;
create policy "Users can report reviews"
on public.review_reports
for insert
to authenticated
with check (
    reported_by = (select auth.uid())
    and status = 'pending'
    and admin_note is null
    and reviewed_by is null
    and public.is_current_user_active()
);

drop policy if exists "Reporters and admins can view review reports"
    on public.review_reports;
create policy "Reporters and admins can view review reports"
on public.review_reports
for select
to authenticated
using (
    reported_by = (select auth.uid())
    or (select public.is_current_user_admin())
);

create or replace function public.admin_get_studentplug_review_reports(p_limit integer default 500)
returns table (
    id uuid,
    review_id uuid,
    reported_by uuid,
    reason text,
    description text,
    status text,
    admin_note text,
    reviewed_by uuid,
    reviewed_at timestamptz,
    created_at timestamptz,
    updated_at timestamptz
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
        report.id,
        report.review_id,
        report.reported_by,
        report.reason,
        report.description,
        report.status,
        report.admin_note,
        report.reviewed_by,
        report.reviewed_at,
        report.created_at,
        report.updated_at
    from public.review_reports as report
    order by
        case report.status
            when 'pending' then 1
            when 'investigating' then 2
            else 3
        end,
        report.created_at desc
    limit least(greatest(coalesce(p_limit, 500), 1), 500);
end;
$$;

alter function public.admin_get_studentplug_review_reports(integer) owner to postgres;
revoke all on function public.admin_get_studentplug_review_reports(integer) from public, anon;
grant execute on function public.admin_get_studentplug_review_reports(integer) to authenticated;

create or replace function public.admin_review_studentplug_review_report(
    p_report_id uuid,
    p_status text,
    p_note text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    report_row public.review_reports%rowtype;
    normalized_note text := nullif(btrim(p_note), '');
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_status not in ('investigating', 'dismissed', 'action_taken') then
        raise exception 'Invalid moderation status.';
    end if;

    if normalized_note is not null and length(normalized_note) > 2000 then
        raise exception 'Administrator note must be 2000 characters or fewer.';
    end if;

    select * into report_row
    from public.review_reports
    where id = p_report_id
    for update;

    if not found then
        raise exception 'Review report was not found.';
    end if;

    update public.review_reports
    set
        status = p_status,
        admin_note = normalized_note,
        reviewed_by = (select auth.uid()),
        reviewed_at = now(),
        updated_at = now()
    where id = p_report_id;

    if p_status = 'action_taken' then
        update public.service_reviews
        set status = 'hidden'
        where id = report_row.review_id;
    end if;

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'review_report_' || p_status,
        'review_report',
        p_report_id,
        jsonb_build_object(
            'review_id', report_row.review_id,
            'reported_by', report_row.reported_by,
            'status', p_status,
            'admin_note', normalized_note
        )
    );

    return true;
end;
$$;

alter function public.admin_review_studentplug_review_report(uuid, text, text) owner to postgres;
revoke all on function public.admin_review_studentplug_review_report(uuid, text, text) from public, anon;
grant execute on function public.admin_review_studentplug_review_report(uuid, text, text) to authenticated;

commit;
