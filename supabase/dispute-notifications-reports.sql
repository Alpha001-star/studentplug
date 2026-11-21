begin;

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
        'dispute'
    ));

create table if not exists public.dispute_activity (
    id uuid primary key default gen_random_uuid(),
    dispute_id uuid not null references public.order_disputes(id) on delete cascade,
    actor_id uuid references auth.users(id) on delete set null,
    activity_type text not null
        check (activity_type in (
            'created',
            'message',
            'admin_reply',
            'status_changed',
            'review_started',
            'resolution_updated',
            'resolved',
            'rejected',
            'evidence_added',
            'report_created'
        )),
    title text not null check (length(btrim(title)) between 1 and 160),
    description text,
    metadata jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create index if not exists dispute_activity_dispute_created_idx
    on public.dispute_activity (dispute_id, created_at);

alter table public.dispute_activity enable row level security;
revoke all on public.dispute_activity from public, anon, authenticated;
grant select on public.dispute_activity to authenticated;

drop policy if exists "Dispute parties and admins can view dispute activity"
    on public.dispute_activity;
create policy "Dispute parties and admins can view dispute activity"
on public.dispute_activity
for select
to authenticated
using (
    exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = dispute_activity.dispute_id
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

create table if not exists public.dispute_review_reports (
    id uuid primary key default gen_random_uuid(),
    dispute_id uuid not null references public.order_disputes(id) on delete cascade,
    reviewer_id uuid not null references auth.users(id) on delete restrict,
    finding text not null check (length(btrim(finding)) between 1 and 3000),
    recommendation text not null check (length(btrim(recommendation)) between 1 and 3000),
    outcome text not null
        check (outcome in (
            'pending',
            'buyer_favoured',
            'seller_favoured',
            'mutual_agreement',
            'no_action'
        )),
    evidence_summary jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists dispute_review_reports_dispute_created_idx
    on public.dispute_review_reports (dispute_id, created_at desc);
create index if not exists dispute_review_reports_reviewer_created_idx
    on public.dispute_review_reports (reviewer_id, created_at desc);

alter table public.dispute_review_reports enable row level security;
revoke all on public.dispute_review_reports from public, anon, authenticated;
grant select on public.dispute_review_reports to authenticated;

drop policy if exists "Dispute parties and admins can view review reports"
    on public.dispute_review_reports;
create policy "Dispute parties and admins can view review reports"
on public.dispute_review_reports
for select
to authenticated
using (
    exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = dispute_review_reports.dispute_id
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

create or replace function public.notify_dispute_users(
    p_dispute_id uuid,
    p_title text,
    p_message text,
    p_include_admins boolean default true
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    inserted_count integer := 0;
begin
    with recipients as (
        select admin_profile.id
        from public.profiles as admin_profile
        where p_include_admins and admin_profile.role = 'admin'
        union
        select dispute.reporter_id
        from public.order_disputes as dispute
        where dispute.id = p_dispute_id
        union
        select service_order.buyer_id
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = p_dispute_id
        union
        select service_order.seller_id
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = p_dispute_id
    )
    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    select
        recipient.id,
        'dispute',
        p_title,
        p_message,
        jsonb_build_object('dispute_id', p_dispute_id)
    from recipients as recipient
    where recipient.id is not null;

    get diagnostics inserted_count = row_count;
    return inserted_count;
end;
$$;

alter function public.notify_dispute_users(uuid, text, text, boolean) owner to postgres;
revoke all on function public.notify_dispute_users(uuid, text, text, boolean) from public, anon, authenticated;
grant execute on function public.notify_dispute_users(uuid, text, text, boolean) to service_role;

create or replace function public.log_dispute_activity(
    p_dispute_id uuid,
    p_actor_id uuid,
    p_activity_type text,
    p_title text,
    p_description text,
    p_metadata jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    activity_id uuid;
begin
    insert into public.dispute_activity (
        dispute_id,
        actor_id,
        activity_type,
        title,
        description,
        metadata
    )
    values (
        p_dispute_id,
        p_actor_id,
        p_activity_type,
        p_title,
        p_description,
        coalesce(p_metadata, '{}'::jsonb)
    )
    returning id into activity_id;

    return activity_id;
end;
$$;

alter function public.log_dispute_activity(uuid, uuid, text, text, text, jsonb) owner to postgres;
revoke all on function public.log_dispute_activity(uuid, uuid, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.log_dispute_activity(uuid, uuid, text, text, text, jsonb) to service_role;

create or replace function public.record_dispute_created()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    perform public.log_dispute_activity(
        new.id,
        new.reporter_id,
        'created',
        'Dispute created',
        'A dispute was opened for the service order.',
        jsonb_build_object('order_id', new.order_id, 'reason', new.reason)
    );
    perform public.notify_dispute_users(
        new.id,
        'New dispute opened',
        'A new dispute requires administrator review.',
        true
    );
    return new;
end;
$$;

alter function public.record_dispute_created() owner to postgres;
revoke all on function public.record_dispute_created() from public, anon, authenticated;

drop trigger if exists dispute_activity_after_insert on public.order_disputes;
create trigger dispute_activity_after_insert
after insert on public.order_disputes
for each row execute function public.record_dispute_created();

create or replace function public.record_dispute_status_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    activity_type text;
    title text;
begin
    if new.status is distinct from old.status then
        activity_type := case
            when new.status = 'resolved' then 'resolved'
            when new.status = 'rejected' then 'rejected'
            when new.status = 'under_review' then 'review_started'
            else 'status_changed'
        end;
        title := case
            when new.status = 'resolved' then 'Dispute resolved'
            when new.status = 'rejected' then 'Dispute rejected'
            when new.status = 'under_review' then 'Review started'
            else 'Dispute status updated'
        end;

        perform public.log_dispute_activity(
            new.id,
            (select auth.uid()),
            activity_type,
            title,
            'Dispute status changed from ' || coalesce(old.status, 'unknown') ||
                ' to ' || coalesce(new.status, 'unknown') || '.',
            jsonb_build_object(
                'old_status', old.status,
                'new_status', new.status,
                'resolution_type', new.resolution_type
            )
        );

        perform public.notify_dispute_users(
            new.id,
            title,
            'The dispute status is now ' || replace(new.status, '_', ' ') || '.',
            true
        );
    elsif new.resolution is distinct from old.resolution
       or new.resolution_note is distinct from old.resolution_note
       or new.resolution_type is distinct from old.resolution_type then
        perform public.log_dispute_activity(
            new.id,
            (select auth.uid()),
            'resolution_updated',
            'Resolution updated',
            'The administrator updated the dispute resolution.',
            jsonb_build_object(
                'resolution_type', new.resolution_type,
                'resolution_note', new.resolution_note
            )
        );
        perform public.notify_dispute_users(
            new.id,
            'Dispute resolution updated',
            'The administrator updated the dispute resolution.',
            true
        );
    end if;

    return new;
end;
$$;

alter function public.record_dispute_status_changed() owner to postgres;
revoke all on function public.record_dispute_status_changed() from public, anon, authenticated;

drop trigger if exists dispute_activity_after_update on public.order_disputes;
create trigger dispute_activity_after_update
after update of status, resolution, resolution_type, resolution_note
on public.order_disputes
for each row execute function public.record_dispute_status_changed();

create or replace function public.record_dispute_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    title text;
    message text;
begin
    if new.is_admin then
        perform public.log_dispute_activity(
            new.dispute_id,
            new.sender_id,
            'admin_reply',
            'Administrator reply',
            'An administrator added a response to the dispute.',
            jsonb_build_object('message_id', new.id)
        );
        title := 'Administrator replied to your dispute';
        message := 'A new administrator response was added to your dispute.';
    else
        perform public.log_dispute_activity(
            new.dispute_id,
            new.sender_id,
            'message',
            'Participant reply',
            'A dispute participant added a response.',
            jsonb_build_object('message_id', new.id)
        );
        title := 'New dispute participant reply';
        message := 'A participant replied to a dispute and may need review.';
    end if;

    perform public.notify_dispute_users(
        new.dispute_id,
        title,
        message,
        new.is_admin = false
    );
    return new;
end;
$$;

alter function public.record_dispute_message() owner to postgres;
revoke all on function public.record_dispute_message() from public, anon, authenticated;

drop trigger if exists dispute_activity_after_message on public.dispute_messages;
create trigger dispute_activity_after_message
after insert on public.dispute_messages
for each row execute function public.record_dispute_message();

create or replace function public.get_dispute_timeline(p_dispute_id uuid)
returns setof public.dispute_activity
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = p_dispute_id
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    ) then
        raise exception 'Dispute not found or access denied.';
    end if;

    return query
    select *
    from public.dispute_activity
    where dispute_id = p_dispute_id
    order by created_at;
end;
$$;

alter function public.get_dispute_timeline(uuid) owner to postgres;
revoke all on function public.get_dispute_timeline(uuid) from public, anon;
grant execute on function public.get_dispute_timeline(uuid) to authenticated;

create or replace function public.admin_generate_dispute_review_report(
    p_dispute_id uuid,
    p_finding text,
    p_recommendation text,
    p_outcome text,
    p_evidence_summary jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    report_id uuid;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if p_outcome not in (
        'pending',
        'buyer_favoured',
        'seller_favoured',
        'mutual_agreement',
        'no_action'
    ) then
        raise exception 'Invalid report outcome.';
    end if;
    if length(btrim(p_finding)) not between 1 and 3000
       or length(btrim(p_recommendation)) not between 1 and 3000 then
        raise exception 'Finding and recommendation must be between 1 and 3000 characters.';
    end if;
    if not exists (
        select 1 from public.order_disputes where id = p_dispute_id
    ) then
        raise exception 'Dispute not found.';
    end if;

    insert into public.dispute_review_reports (
        dispute_id,
        reviewer_id,
        finding,
        recommendation,
        outcome,
        evidence_summary
    )
    values (
        p_dispute_id,
        (select auth.uid()),
        btrim(p_finding),
        btrim(p_recommendation),
        p_outcome,
        coalesce(p_evidence_summary, '{}'::jsonb)
    )
    returning id into report_id;

    perform public.log_dispute_activity(
        p_dispute_id,
        (select auth.uid()),
        'report_created',
        'Review report created',
        'An administrator generated a formal dispute review report.',
        jsonb_build_object('report_id', report_id, 'outcome', p_outcome)
    );

    perform public.notify_dispute_users(
        p_dispute_id,
        'Dispute review report created',
        'An administrator generated a formal review report.',
        true
    );

    return report_id;
end;
$$;

alter function public.admin_generate_dispute_review_report(uuid, text, text, text, jsonb) owner to postgres;
revoke all on function public.admin_generate_dispute_review_report(uuid, text, text, text, jsonb) from public, anon;
grant execute on function public.admin_generate_dispute_review_report(uuid, text, text, text, jsonb) to authenticated;

create or replace function public.admin_get_dispute_review_reports(p_dispute_id uuid default null)
returns setof public.dispute_review_reports
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    return query
    select *
    from public.dispute_review_reports
    where p_dispute_id is null or dispute_id = p_dispute_id
    order by created_at desc;
end;
$$;

alter function public.admin_get_dispute_review_reports(uuid) owner to postgres;
revoke all on function public.admin_get_dispute_review_reports(uuid) from public, anon;
grant execute on function public.admin_get_dispute_review_reports(uuid) to authenticated;

create or replace function public.get_dispute_review_reports(p_dispute_id uuid)
returns setof public.dispute_review_reports
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = p_dispute_id
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    ) then
        raise exception 'Dispute not found or access denied.';
    end if;

    return query
    select *
    from public.dispute_review_reports
    where dispute_id = p_dispute_id
    order by created_at desc;
end;
$$;

alter function public.get_dispute_review_reports(uuid) owner to postgres;
revoke all on function public.get_dispute_review_reports(uuid) from public, anon;
grant execute on function public.get_dispute_review_reports(uuid) to authenticated;

commit;
