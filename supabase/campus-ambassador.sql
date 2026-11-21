begin;

create table if not exists public.campus_ambassador_applications (
    id uuid primary key default gen_random_uuid(),
    student_id uuid not null unique references auth.users(id) on delete cascade,
    university text not null check (length(btrim(university)) between 2 and 200),
    department text check (department is null or length(department) <= 200),
    level text,
    why_join text not null check (length(btrim(why_join)) between 30 and 1500),
    experience text check (experience is null or length(experience) <= 1000),
    social_media text,
    status text not null default 'pending'
        check (status in ('pending', 'approved', 'rejected', 'suspended')),
    ambassador_code text unique,
    admin_note text check (admin_note is null or length(admin_note) <= 2000),
    reviewed_by uuid references auth.users(id) on delete set null,
    reviewed_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists campus_ambassador_status_created_idx
    on public.campus_ambassador_applications (status, created_at desc);

alter table public.campus_ambassador_applications enable row level security;
revoke all on public.campus_ambassador_applications from public, anon, authenticated;
grant select, insert on public.campus_ambassador_applications to authenticated;

drop policy if exists "Students can view their ambassador application"
    on public.campus_ambassador_applications;
create policy "Students can view their ambassador application"
on public.campus_ambassador_applications
for select
to authenticated
using (
    student_id = (select auth.uid())
    or (select public.is_current_user_admin())
);

drop policy if exists "Students can submit their ambassador application"
    on public.campus_ambassador_applications;
create policy "Students can submit their ambassador application"
on public.campus_ambassador_applications
for insert
to authenticated
with check (
    student_id = (select auth.uid())
    and status = 'pending'
    and public.is_current_user_active()
    and exists (
        select 1
        from public.profiles
        where id = (select auth.uid())
          and role = 'student'
    )
);

alter table public.notifications
    drop constraint if exists notifications_event_type_check;
alter table public.notifications
    add constraint notifications_event_type_check
    check (event_type in (
        'message',
        'application',
        'order',
        'wallet',
        'referral',
        'verification',
        'fraud_alert',
        'dispute',
        'referral_reward',
        'ambassador'
    ));

create or replace function public.notify_ambassador_application()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    values (
        new.student_id,
        'ambassador',
        'Campus ambassador application submitted',
        'Your campus ambassador application is awaiting administrator review.',
        jsonb_build_object('application_id', new.id, 'status', new.status)
    );

    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    select
        profile.id,
        'ambassador',
        'New campus ambassador application',
        'A student submitted a campus ambassador application.',
        jsonb_build_object('application_id', new.id, 'student_id', new.student_id)
    from public.profiles as profile
    where profile.role = 'admin';

    return new;
end;
$$;

alter function public.notify_ambassador_application() owner to postgres;
revoke all on function public.notify_ambassador_application() from public, anon, authenticated;

drop trigger if exists notify_ambassador_application on public.campus_ambassador_applications;
create trigger notify_ambassador_application
after insert on public.campus_ambassador_applications
for each row execute function public.notify_ambassador_application();

create or replace function public.admin_review_campus_ambassador(
    p_application_id uuid,
    p_status text,
    p_admin_note text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    application_row public.campus_ambassador_applications%rowtype;
    normalized_note text := nullif(btrim(p_admin_note), '');
    generated_code text;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if p_status not in ('approved', 'rejected', 'suspended') then
        raise exception 'Invalid ambassador application status.';
    end if;

    select * into application_row
    from public.campus_ambassador_applications
    where id = p_application_id
    for update;

    if not found then
        raise exception 'Ambassador application was not found.';
    end if;

    generated_code := application_row.ambassador_code;
    if p_status = 'approved' and generated_code is null then
        loop
            generated_code := 'AMB-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
            exit when not exists (
                select 1
                from public.campus_ambassador_applications
                where ambassador_code = generated_code
            );
        end loop;
    end if;

    update public.campus_ambassador_applications
    set
        status = p_status,
        ambassador_code = case when p_status = 'approved' then generated_code else ambassador_code end,
        admin_note = normalized_note,
        reviewed_by = (select auth.uid()),
        reviewed_at = now(),
        updated_at = now()
    where id = p_application_id;

    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    values (
        application_row.student_id,
        'ambassador',
        case
            when p_status = 'approved' then 'Campus ambassador application approved'
            when p_status = 'rejected' then 'Campus ambassador application rejected'
            else 'Campus ambassador status suspended'
        end,
        case
            when p_status = 'approved'
                then 'Congratulations! Your ambassador code is ' || generated_code || '.'
            when p_status = 'rejected'
                then coalesce(normalized_note, 'Your campus ambassador application was not approved.')
            else coalesce(normalized_note, 'Your campus ambassador status was suspended.')
        end,
        jsonb_build_object(
            'application_id', p_application_id,
            'status', p_status,
            'ambassador_code', generated_code
        )
    );

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'ambassador_application_' || p_status,
        'campus_ambassador_application',
        p_application_id,
        jsonb_build_object(
            'student_id', application_row.student_id,
            'status', p_status,
            'ambassador_code', generated_code,
            'admin_note', normalized_note
        )
    );

    return p_status;
end;
$$;

alter function public.admin_review_campus_ambassador(uuid, text, text) owner to postgres;
revoke all on function public.admin_review_campus_ambassador(uuid, text, text) from public, anon;
grant execute on function public.admin_review_campus_ambassador(uuid, text, text) to authenticated;

commit;
