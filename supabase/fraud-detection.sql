begin;

create table if not exists public.fraud_alerts (
    id uuid primary key default gen_random_uuid(),
    alert_type text not null
        check (alert_type in (
            'scam_report',
            'order_dispute',
            'suspicious_wallet_activity',
            'rapid_withdrawal',
            'repeated_report',
            'support_fraud_claim'
        )),
    severity text not null default 'medium'
        check (severity in ('low', 'medium', 'high', 'critical')),
    status text not null default 'open'
        check (status in ('open', 'investigating', 'resolved', 'dismissed')),
    subject_user_id uuid references auth.users(id) on delete set null,
    reporter_user_id uuid references auth.users(id) on delete set null,
    source_type text not null,
    source_id text not null,
    title text not null check (length(btrim(title)) between 1 and 160),
    description text not null check (length(btrim(description)) between 1 and 4000),
    risk_score integer not null default 0
        check (risk_score between 0 and 100),
    evidence jsonb not null default '{}'::jsonb,
    admin_note text,
    reviewed_by uuid references auth.users(id) on delete set null,
    reviewed_at timestamptz,
    resolved_by uuid references auth.users(id) on delete set null,
    resolved_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (alert_type, source_type, source_id)
);

create index if not exists fraud_alerts_status_created_idx
    on public.fraud_alerts (status, created_at desc);
create index if not exists fraud_alerts_subject_created_idx
    on public.fraud_alerts (subject_user_id, created_at desc);
create index if not exists fraud_alerts_severity_status_idx
    on public.fraud_alerts (severity, status);

alter table public.fraud_alerts enable row level security;
revoke all on public.fraud_alerts from public, anon, authenticated;
grant select on public.fraud_alerts to authenticated;
grant all on public.fraud_alerts to service_role;

drop policy if exists "Admins can view fraud alerts"
    on public.fraud_alerts;
create policy "Admins can view fraud alerts"
on public.fraud_alerts
for select
to authenticated
using ((select public.is_current_user_admin()));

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
        'fraud_alert'
    ));

create or replace function public.create_fraud_alert(
    p_alert_type text,
    p_severity text,
    p_subject_user_id uuid,
    p_reporter_user_id uuid,
    p_source_type text,
    p_source_id text,
    p_title text,
    p_description text,
    p_risk_score integer,
    p_evidence jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    alert_id uuid;
begin
    if p_alert_type not in (
        'scam_report',
        'order_dispute',
        'suspicious_wallet_activity',
        'rapid_withdrawal',
        'repeated_report',
        'support_fraud_claim'
    ) then
        raise exception 'Invalid fraud alert type.';
    end if;

    insert into public.fraud_alerts (
        alert_type,
        severity,
        subject_user_id,
        reporter_user_id,
        source_type,
        source_id,
        title,
        description,
        risk_score,
        evidence
    )
    values (
        p_alert_type,
        p_severity,
        p_subject_user_id,
        p_reporter_user_id,
        p_source_type,
        p_source_id,
        p_title,
        p_description,
        greatest(0, least(coalesce(p_risk_score, 0), 100)),
        coalesce(p_evidence, '{}'::jsonb)
    )
    on conflict (alert_type, source_type, source_id) do update
    set
        severity = case
            when excluded.severity = 'critical'
                or public.fraud_alerts.severity = 'critical' then 'critical'
            when excluded.severity = 'high'
                or public.fraud_alerts.severity = 'high' then 'high'
            when excluded.severity = 'medium'
                or public.fraud_alerts.severity = 'medium' then 'medium'
            else 'low'
        end,
        risk_score = greatest(public.fraud_alerts.risk_score, excluded.risk_score),
        evidence = public.fraud_alerts.evidence || excluded.evidence,
        updated_at = now()
    returning id into alert_id;

    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    select
        profile.id,
        'fraud_alert',
        'New fraud alert',
        p_title,
        jsonb_build_object(
            'alert_id', alert_id,
            'severity', p_severity,
            'risk_score', greatest(0, least(coalesce(p_risk_score, 0), 100)),
            'alert_type', p_alert_type
        )
    from public.profiles as profile
    where profile.role = 'admin';

    return alert_id;
end;
$$;

alter function public.create_fraud_alert(text, text, uuid, uuid, text, text, text, text, integer, jsonb) owner to postgres;
revoke all on function public.create_fraud_alert(text, text, uuid, uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;
grant execute on function public.create_fraud_alert(text, text, uuid, uuid, text, text, text, text, integer, jsonb) to service_role;

create or replace function public.detect_report_fraud()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    subject_id uuid;
    report_count integer;
begin
    if new.target_type = 'job' then
        select employer_id into subject_id from public.jobs where id = new.target_id;
    elsif new.target_type = 'service' then
        select seller_id into subject_id from public.services where id = new.target_id;
    end if;

    select count(*)
    into report_count
    from public.platform_reports
    where target_type = new.target_type
      and target_id = new.target_id;

    if report_count >= 3 then
        perform public.create_fraud_alert(
            'repeated_report',
            'high',
            subject_id,
            new.reporter_id,
            'platform_report_target',
            new.target_type || ':' || new.target_id::text,
            'Repeated scam or abuse reports',
            'A target has received three or more user reports and should be reviewed.',
            85,
            jsonb_build_object('report_count', report_count, 'target_type', new.target_type)
        );
    else
        perform public.create_fraud_alert(
            'scam_report',
            'medium',
            subject_id,
            new.reporter_id,
            'platform_report',
            new.id::text,
            'Potential scam report',
            'A user reported possible fraudulent or abusive content.',
            55,
            jsonb_build_object(
                'reason', new.reason,
                'target_type', new.target_type,
                'target_id', new.target_id
            )
        );
    end if;

    return new;
end;
$$;

alter function public.detect_report_fraud() owner to postgres;
revoke all on function public.detect_report_fraud() from public, anon, authenticated;

drop trigger if exists fraud_detect_platform_report on public.platform_reports;
create trigger fraud_detect_platform_report
after insert on public.platform_reports
for each row execute function public.detect_report_fraud();

create or replace function public.detect_dispute_fraud()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    subject_id uuid;
    dispute_count integer;
begin
    select seller_id into subject_id
    from public.service_orders
    where id = new.order_id;

    select count(*)
    into dispute_count
    from public.order_disputes
    where reporter_id = new.reporter_id;

    perform public.create_fraud_alert(
        'order_dispute',
        case when dispute_count >= 3 then 'high' else 'medium' end,
        subject_id,
        new.reporter_id,
        'order_dispute',
        new.id::text,
        'Service order dispute',
        'An order dispute may indicate a fraudulent delivery or payment dispute.',
        case when dispute_count >= 3 then 80 else 65 end,
        jsonb_build_object(
            'order_id', new.order_id,
            'reason', new.reason,
            'reporter_dispute_count', dispute_count
        )
    );

    return new;
end;
$$;

alter function public.detect_dispute_fraud() owner to postgres;
revoke all on function public.detect_dispute_fraud() from public, anon, authenticated;

drop trigger if exists fraud_detect_order_dispute on public.order_disputes;
create trigger fraud_detect_order_dispute
after insert on public.order_disputes
for each row execute function public.detect_dispute_fraud();

create or replace function public.detect_wallet_fraud()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    rapid_debits integer;
begin
    if new.status in ('failed', 'reversed') then
        perform public.create_fraud_alert(
            'suspicious_wallet_activity',
            'high',
            new.user_id,
            null,
            'wallet_transaction',
            new.id::text,
            'Failed or reversed wallet activity',
            'A wallet transaction failed or was reversed and may require review.',
            75,
            jsonb_build_object(
                'transaction_type', new.transaction_type,
                'category', new.category,
                'amount_kobo', new.amount_kobo,
                'status', new.status
            )
        );
    end if;

    return new;
end;
$$;

alter function public.detect_wallet_fraud() owner to postgres;
revoke all on function public.detect_wallet_fraud() from public, anon, authenticated;

drop trigger if exists fraud_detect_wallet_transaction on public.wallet_transactions;
create trigger fraud_detect_wallet_transaction
after insert or update of status on public.wallet_transactions
for each row execute function public.detect_wallet_fraud();

create or replace function public.detect_rapid_withdrawals()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    withdrawal_count integer;
    withdrawal_total bigint;
begin
    select count(*), coalesce(sum(amount_kobo), 0)
    into withdrawal_count, withdrawal_total
    from public.withdrawal_requests
    where user_id = new.user_id
      and created_at >= now() - interval '24 hours';

    if withdrawal_count >= 3 then
        perform public.create_fraud_alert(
            'rapid_withdrawal',
            'high',
            new.user_id,
            null,
            'withdrawal_user',
            new.user_id::text,
            'Rapid withdrawal activity',
            'A user submitted three or more withdrawal requests within 24 hours.',
            80,
            jsonb_build_object(
                'withdrawal_count', withdrawal_count,
                'withdrawal_total_kobo', withdrawal_total,
                'window_hours', 24
            )
        );
    end if;

    return new;
end;
$$;

alter function public.detect_rapid_withdrawals() owner to postgres;
revoke all on function public.detect_rapid_withdrawals() from public, anon, authenticated;

drop trigger if exists fraud_detect_rapid_withdrawal on public.withdrawal_requests;
create trigger fraud_detect_rapid_withdrawal
after insert on public.withdrawal_requests
for each row execute function public.detect_rapid_withdrawals();

create or replace function public.admin_list_fraud_alerts(
    p_status text default 'all',
    p_limit integer default 500
)
returns setof public.fraud_alerts
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_status not in ('all', 'open', 'investigating', 'resolved', 'dismissed') then
        raise exception 'Invalid fraud alert status.';
    end if;

    return query
    select *
    from public.fraud_alerts as alert
    where p_status = 'all' or alert.status = p_status
    order by
        case alert.severity
            when 'critical' then 1
            when 'high' then 2
            when 'medium' then 3
            else 4
        end,
        alert.created_at desc
    limit least(greatest(coalesce(p_limit, 500), 1), 500);
end;
$$;

alter function public.admin_list_fraud_alerts(text, integer) owner to postgres;
revoke all on function public.admin_list_fraud_alerts(text, integer) from public, anon;
grant execute on function public.admin_list_fraud_alerts(text, integer) to authenticated;

create or replace function public.admin_review_fraud_alert(
    p_alert_id uuid,
    p_status text,
    p_admin_note text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    alert_row public.fraud_alerts%rowtype;
    normalized_note text := nullif(btrim(p_admin_note), '');
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if p_status not in ('investigating', 'resolved', 'dismissed') then
        raise exception 'Invalid fraud alert decision.';
    end if;
    if normalized_note is not null and length(normalized_note) > 4000 then
        raise exception 'Admin note is too long.';
    end if;

    select * into alert_row
    from public.fraud_alerts
    where id = p_alert_id
    for update;

    if not found then
        raise exception 'Fraud alert was not found.';
    end if;
    if alert_row.status in ('resolved', 'dismissed') then
        raise exception 'This fraud alert has already been closed.';
    end if;

    update public.fraud_alerts
    set
        status = p_status,
        admin_note = normalized_note,
        reviewed_by = case when p_status = 'investigating' then (select auth.uid()) else reviewed_by end,
        reviewed_at = case when p_status = 'investigating' then now() else reviewed_at end,
        resolved_by = case when p_status in ('resolved', 'dismissed') then (select auth.uid()) else resolved_by end,
        resolved_at = case when p_status in ('resolved', 'dismissed') then now() else resolved_at end,
        updated_at = now()
    where id = p_alert_id;

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'fraud_alert_' || p_status,
        'fraud_alert',
        p_alert_id,
        jsonb_build_object(
            'subject_user_id', alert_row.subject_user_id,
            'alert_type', alert_row.alert_type,
            'risk_score', alert_row.risk_score,
            'admin_note', normalized_note
        )
    );

    return true;
end;
$$;

alter function public.admin_review_fraud_alert(uuid, text, text) owner to postgres;
revoke all on function public.admin_review_fraud_alert(uuid, text, text) from public, anon;
grant execute on function public.admin_review_fraud_alert(uuid, text, text) to authenticated;

create or replace function public.admin_get_studentplug_fraud_alerts(p_limit integer default 500)
returns table (
    id uuid,
    alert_type text,
    severity text,
    status text,
    user_id uuid,
    reporter_user_id uuid,
    related_record_id text,
    title text,
    description text,
    risk_score integer,
    details jsonb,
    evidence jsonb,
    admin_note text,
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
        alert.id,
        alert.alert_type,
        alert.severity,
        alert.status,
        alert.subject_user_id,
        alert.reporter_user_id,
        alert.source_id,
        alert.title,
        alert.description,
        alert.risk_score,
        alert.evidence,
        alert.evidence,
        alert.admin_note,
        alert.created_at,
        alert.updated_at
    from public.fraud_alerts as alert
    order by
        case alert.severity
            when 'critical' then 1
            when 'high' then 2
            when 'medium' then 3
            else 4
        end,
        alert.created_at desc
    limit least(greatest(coalesce(p_limit, 500), 1), 500);
end;
$$;

alter function public.admin_get_studentplug_fraud_alerts(integer) owner to postgres;
revoke all on function public.admin_get_studentplug_fraud_alerts(integer) from public, anon;
grant execute on function public.admin_get_studentplug_fraud_alerts(integer) to authenticated;

create or replace function public.admin_update_studentplug_fraud_alert(
    p_alert_id uuid,
    p_status text,
    p_admin_note text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    normalized_status text;
begin
    normalized_status := case
        when p_status = 'false_positive' then 'dismissed'
        else p_status
    end;

    if normalized_status = 'open' then
        if not public.is_current_user_admin() then
            raise exception 'Administrator access required.';
        end if;

        update public.fraud_alerts
        set
            status = 'open',
            admin_note = nullif(btrim(p_admin_note), ''),
            updated_at = now()
        where id = p_alert_id
          and status not in ('resolved', 'dismissed');

        return found;
    end if;

    return public.admin_review_fraud_alert(
        p_alert_id,
        normalized_status,
        p_admin_note
    );
end;
$$;

alter function public.admin_update_studentplug_fraud_alert(uuid, text, text) owner to postgres;
revoke all on function public.admin_update_studentplug_fraud_alert(uuid, text, text) from public, anon;
grant execute on function public.admin_update_studentplug_fraud_alert(uuid, text, text) to authenticated;

create or replace function public.admin_run_studentplug_fraud_scan()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    before_count integer;
    after_count integer;
    transaction_row record;
    withdrawal_row record;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    before_count := (select count(*) from public.fraud_alerts);

    for transaction_row in
        select *
        from public.wallet_transactions
        where status in ('failed', 'reversed')
          and created_at >= now() - interval '30 days'
    loop
        perform public.create_fraud_alert(
            'suspicious_wallet_activity',
            'high',
            transaction_row.user_id,
            null,
            'wallet_transaction',
            transaction_row.id::text,
            'Failed or reversed wallet activity',
            'The security scan found failed or reversed wallet activity.',
            75,
            jsonb_build_object(
                'transaction_type', transaction_row.transaction_type,
                'category', transaction_row.category,
                'amount_kobo', transaction_row.amount_kobo,
                'status', transaction_row.status,
                'scan', true
            )
        );
    end loop;

    for withdrawal_row in
        select
            user_id,
            count(*)::integer as withdrawal_count,
            coalesce(sum(amount_kobo), 0)::bigint as withdrawal_total
        from public.withdrawal_requests
        where created_at >= now() - interval '24 hours'
        group by user_id
        having count(*) >= 3
    loop
        perform public.create_fraud_alert(
            'rapid_withdrawal',
            'high',
            withdrawal_row.user_id,
            null,
            'withdrawal_user',
            withdrawal_row.user_id::text,
            'Rapid withdrawal activity',
            'The security scan found three or more withdrawal requests within 24 hours.',
            80,
            jsonb_build_object(
                'withdrawal_count', withdrawal_row.withdrawal_count,
                'withdrawal_total_kobo', withdrawal_row.withdrawal_total,
                'window_hours', 24,
                'scan', true
            )
        );
    end loop;

    after_count := (select count(*) from public.fraud_alerts);
    return greatest(after_count - before_count, 0);
end;
$$;

alter function public.admin_run_studentplug_fraud_scan() owner to postgres;
revoke all on function public.admin_run_studentplug_fraud_scan() from public, anon;
grant execute on function public.admin_run_studentplug_fraud_scan() to authenticated;

commit;
