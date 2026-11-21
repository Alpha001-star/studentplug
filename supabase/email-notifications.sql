begin;

create table if not exists public.email_notifications (
    id uuid primary key default gen_random_uuid(),
    user_id uuid references auth.users(id) on delete cascade,
    recipient_email text not null
        check (
            length(btrim(recipient_email)) between 3 and 320
            and recipient_email !~ '[[:space:]]'
        ),
    recipient_name text,
    event_type text not null
        check (length(btrim(event_type)) between 1 and 100),
    subject text not null
        check (length(btrim(subject)) between 1 and 998),
    template_id integer
        check (template_id is null or template_id > 0),
    template_params jsonb not null default '{}'::jsonb,
    html_content text,
    text_content text,
    status text not null default 'queued'
        check (status in ('queued', 'processing', 'sent', 'failed', 'cancelled')),
    attempt_count integer not null default 0
        check (attempt_count >= 0),
    max_attempts smallint not null default 5
        check (max_attempts between 1 and 10),
    scheduled_at timestamptz not null default now(),
    last_attempt_at timestamptz,
    lock_expires_at timestamptz,
    provider_message_id text,
    last_error text
        check (last_error is null or length(last_error) <= 2000),
    idempotency_key text unique,
    sent_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (
        template_id is not null
        or html_content is not null
        or text_content is not null
    )
);

create index if not exists email_notifications_queue_idx
    on public.email_notifications (scheduled_at, created_at)
    where status = 'queued';

create index if not exists email_notifications_user_created_idx
    on public.email_notifications (user_id, created_at desc)
    where user_id is not null;

alter table public.email_notifications enable row level security;

revoke all on public.email_notifications from public, anon, authenticated;
grant all on public.email_notifications to service_role;

create or replace function public.claim_email_notifications(p_batch_size integer default 10)
returns setof public.email_notifications
language plpgsql
security definer
set search_path = ''
as $$
begin
    update public.email_notifications
    set status = 'failed',
        lock_expires_at = null,
        last_error = coalesce(last_error, 'Processing lease expired after maximum attempts.'),
        updated_at = now()
    where status = 'processing'
      and lock_expires_at <= now()
      and attempt_count >= max_attempts;

    return query
    with candidates as (
        select email.id
        from public.email_notifications as email
        where (
            (email.status = 'queued' and email.scheduled_at <= now())
            or (email.status = 'processing' and email.lock_expires_at <= now())
        )
          and email.attempt_count < email.max_attempts
        order by email.scheduled_at, email.created_at
        limit least(greatest(coalesce(p_batch_size, 10), 1), 10)
        for update skip locked
    )
    update public.email_notifications as email
    set status = 'processing',
        attempt_count = email.attempt_count + 1,
        last_attempt_at = now(),
        lock_expires_at = now() + interval '5 minutes',
        updated_at = now()
    from candidates
    where email.id = candidates.id
    returning email.*;
end;
$$;

alter function public.claim_email_notifications(integer) owner to postgres;
revoke all on function public.claim_email_notifications(integer)
    from public, anon, authenticated;
grant execute on function public.claim_email_notifications(integer) to service_role;

create or replace function public.admin_list_email_outbox(p_limit integer default 500)
returns table (
    id uuid,
    recipient_email text,
    subject text,
    status text,
    attempts integer,
    created_at timestamptz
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
        email.id,
        email.recipient_email,
        email.subject,
        case email.status
            when 'queued' then 'pending'
            when 'processing' then 'sending'
            else email.status
        end::text,
        email.attempt_count,
        email.created_at
    from public.email_notifications as email
    order by email.created_at desc
    limit least(greatest(coalesce(p_limit, 500), 1), 500);
end;
$$;

alter function public.admin_list_email_outbox(integer) owner to postgres;
revoke all on function public.admin_list_email_outbox(integer) from public, anon;
grant execute on function public.admin_list_email_outbox(integer) to authenticated;

create or replace function public.admin_retry_studentplug_email(p_email_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    changed_count integer;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    update public.email_notifications
    set status = 'queued',
        attempt_count = 0,
        scheduled_at = now(),
        lock_expires_at = null,
        last_error = null,
        updated_at = now()
    where id = p_email_id
      and status = 'failed';

    get diagnostics changed_count = row_count;
    return changed_count = 1;
end;
$$;

alter function public.admin_retry_studentplug_email(uuid) owner to postgres;
revoke all on function public.admin_retry_studentplug_email(uuid) from public, anon;
grant execute on function public.admin_retry_studentplug_email(uuid) to authenticated;

create or replace function public.admin_send_studentplug_announcement(
    p_title text,
    p_message text,
    p_target text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    normalized_title text := btrim(p_title);
    normalized_message text := btrim(p_message);
    inserted_count integer := 0;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if length(normalized_title) not between 1 and 998 then
        raise exception 'Announcement title must be between 1 and 998 characters.';
    end if;
    if length(normalized_message) not between 1 and 5000 then
        raise exception 'Announcement message must be between 1 and 5000 characters.';
    end if;
    if p_target not in ('all', 'student', 'employer') then
        raise exception 'Invalid announcement audience.';
    end if;

    insert into public.email_notifications (
        user_id,
        recipient_email,
        recipient_name,
        event_type,
        subject,
        html_content,
        text_content,
        idempotency_key
    )
    select
        profile.id,
        profile.email,
        profile.full_name,
        'admin_announcement',
        normalized_title,
        '<p>' || replace(normalized_message, E'\n', '<br>') || '</p>',
        normalized_message,
        'announcement-' || gen_random_uuid()::text
    from public.profiles as profile
    where nullif(btrim(profile.email), '') is not null
      and (
          p_target = 'all'
          or (p_target = 'student' and profile.role = 'student')
          or (p_target = 'employer' and profile.role = 'employer')
      );

    get diagnostics inserted_count = row_count;
    return inserted_count;
end;
$$;

alter function public.admin_send_studentplug_announcement(text, text, text) owner to postgres;
revoke all on function public.admin_send_studentplug_announcement(text, text, text) from public, anon;
grant execute on function public.admin_send_studentplug_announcement(text, text, text) to authenticated;

commit;
