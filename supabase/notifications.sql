-- In-app notifications for messages, applications, orders, wallet credits,
-- referrals, and account-verification decisions.
-- Re-run after applying any source-table migration that was unavailable when
-- this file was first run; missing event triggers are reported as notices.

begin;

create table if not exists public.notifications (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    event_type text not null
        check (event_type in (
            'message',
            'application',
            'order',
            'wallet',
            'referral',
            'verification'
        )),
    title text not null
        check (length(btrim(title)) between 1 and 160),
    message text not null
        check (length(btrim(message)) between 1 and 2000),
    metadata jsonb not null default '{}'::jsonb,
    is_read boolean not null default false,
    created_at timestamptz not null default now()
);

create index if not exists notifications_user_created_idx
    on public.notifications (user_id, created_at desc);

create index if not exists notifications_unread_user_created_idx
    on public.notifications (user_id, created_at desc)
    where not is_read;

alter table public.notifications enable row level security;

revoke all on public.notifications from public, anon, authenticated;
grant select on public.notifications to authenticated;
grant update (is_read) on public.notifications to authenticated;

drop policy if exists "Users can read their notifications"
    on public.notifications;
create policy "Users can read their notifications"
on public.notifications
for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists "Users can mark their notifications as read"
    on public.notifications;
create policy "Users can mark their notifications as read"
on public.notifications
for update
to authenticated
using (user_id = (select auth.uid()))
with check (
    user_id = (select auth.uid())
    and is_read
);

create or replace function public.notify_message_recipient()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    recipient_user_id uuid;
begin
    for recipient_user_id in
        select participant.user_id
        from public.conversation_participants as participant
        where participant.conversation_id = new.conversation_id
          and participant.user_id <> new.sender_id
    loop
        insert into public.notifications (
            user_id,
            event_type,
            title,
            message,
            metadata
        )
        values (
            recipient_user_id,
            'message',
            'New message',
            'You received a new message.',
            jsonb_build_object(
                'conversation_id', new.conversation_id,
                'message_id', new.id
            )
        );
    end loop;
    return new;
end;
$$;

alter function public.notify_message_recipient() owner to postgres;
revoke all on function public.notify_message_recipient()
    from public, anon, authenticated;

create or replace function public.notify_job_application()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    employer_user_id uuid;
begin
    if tg_op = 'INSERT' then
        select job.employer_id
        into employer_user_id
        from public.jobs as job
        where job.id = new.job_id;

        if employer_user_id is not null
           and employer_user_id <> new.student_id then
            insert into public.notifications (
                user_id,
                event_type,
                title,
                message,
                metadata
            )
            values (
                employer_user_id,
                'application',
                'New job application',
                'A student has applied for one of your jobs.',
                jsonb_build_object(
                    'application_id', new.id,
                    'job_id', new.job_id
                )
            );
        end if;
        return new;
    end if;

    if new.status is not distinct from old.status then
        return new;
    end if;

    if new.student_id is not null then
        insert into public.notifications (
            user_id,
            event_type,
            title,
            message,
            metadata
        )
        values (
            new.student_id,
            'application',
            'Application status updated',
            'Your job application is now ' || replace(new.status, '_', ' ') || '.',
            jsonb_build_object(
                'application_id', new.id,
                'job_id', new.job_id,
                'status', new.status
            )
        );
    end if;
    return new;
end;
$$;

alter function public.notify_job_application() owner to postgres;
revoke all on function public.notify_job_application()
    from public, anon, authenticated;

create or replace function public.notify_service_order_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    actor_user_id uuid := (select auth.uid());
    recipient_user_id uuid;
    status_label text;
begin
    if tg_op = 'INSERT' then
        if new.seller_id is distinct from actor_user_id then
            insert into public.notifications (
                user_id,
                event_type,
                title,
                message,
                metadata
            )
            values (
                new.seller_id,
                'order',
                'New service order',
                'A new order is waiting in your dashboard.',
                jsonb_build_object(
                    'order_id', new.id,
                    'status', new.status
                )
            );
        end if;
        return new;
    end if;

    if new.status is not distinct from old.status then
        return new;
    end if;

    status_label := replace(new.status, '_', ' ');
    for recipient_user_id in
        select party.user_id
        from (values (new.buyer_id), (new.seller_id)) as party(user_id)
        where party.user_id is not null
          and party.user_id is distinct from actor_user_id
    loop
        insert into public.notifications (
            user_id,
            event_type,
            title,
            message,
            metadata
        )
        values (
            recipient_user_id,
            'order',
            'Service order updated',
            'Your service order is now ' || status_label || '.',
            jsonb_build_object(
                'order_id', new.id,
                'status', new.status
            )
        );
    end loop;
    return new;
end;
$$;

alter function public.notify_service_order_update() owner to postgres;
revoke all on function public.notify_service_order_update()
    from public, anon, authenticated;

create or replace function public.notify_wallet_transaction()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    notification_title text;
    notification_message text;
begin
    if new.status is distinct from 'posted' then
        return new;
    end if;

    if tg_op = 'UPDATE' then
        if old.status is not distinct from 'posted' then
            return new;
        end if;
    end if;

    if new.transaction_type = 'credit' then
        notification_title := 'Wallet credited';
        notification_message := 'A payment has been added to your wallet.';
    else
        notification_title := 'Wallet transaction posted';
        notification_message := 'A wallet transaction has been posted to your account.';
    end if;

    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    values (
        new.user_id,
        'wallet',
        notification_title,
        notification_message,
        jsonb_build_object(
            'transaction_id', new.id,
            'category', new.category,
            'amount_kobo', new.amount_kobo
        )
    );
    return new;
end;
$$;

alter function public.notify_wallet_transaction() owner to postgres;
revoke all on function public.notify_wallet_transaction()
    from public, anon, authenticated;

create or replace function public.notify_referral_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    notification_title text;
    notification_message text;
begin
    if tg_op = 'INSERT' then
        notification_title := 'New referral';
        notification_message := 'Someone joined StudentPlug using your referral code.';
    else
        if new.status is not distinct from old.status then
            if new.reward_amount_kobo is not distinct from old.reward_amount_kobo then
                return new;
            end if;
            notification_title := 'Referral reward updated';
            notification_message := 'A referral reward has been updated.';
        else
            notification_title := 'Referral updated';
            notification_message :=
                'A referral is now ' || replace(new.status, '_', ' ') || '.';
        end if;
    end if;

    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    values (
        new.referrer_id,
        'referral',
        notification_title,
        notification_message,
        jsonb_build_object(
            'referral_id', new.id,
            'status', new.status,
            'reward_amount_kobo', new.reward_amount_kobo
        )
    );
    return new;
end;
$$;

alter function public.notify_referral_update() owner to postgres;
revoke all on function public.notify_referral_update()
    from public, anon, authenticated;

create or replace function public.notify_verification_decision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.status is not distinct from old.status
       or new.status not in ('approved', 'rejected') then
        return new;
    end if;

    insert into public.notifications (
        user_id,
        event_type,
        title,
        message,
        metadata
    )
    values (
        new.user_id,
        'verification',
        case
            when new.status = 'approved' then 'Account verified'
            else 'Verification update'
        end,
        case
            when new.status = 'approved'
                then 'Your account verification request was approved.'
            else 'Your account verification request was rejected. Check your account for the review note.'
        end,
        jsonb_build_object(
            'verification_request_id', new.id,
            'status', new.status
        )
    );
    return new;
end;
$$;

alter function public.notify_verification_decision() owner to postgres;
revoke all on function public.notify_verification_decision()
    from public, anon, authenticated;

do $$
begin
    if to_regclass('public.messages') is not null
       and to_regclass('public.conversation_participants') is not null then
        execute 'drop trigger if exists notifications_after_message_insert on public.messages';
        execute 'create trigger notifications_after_message_insert after insert on public.messages for each row execute function public.notify_message_recipient()';
    else
        raise notice 'Message notifications skipped: apply supabase/messaging.sql, then rerun supabase/notifications.sql.';
    end if;

    if to_regclass('public.applications') is not null
       and to_regclass('public.jobs') is not null then
        execute 'drop trigger if exists notifications_after_application_insert on public.applications';
        execute 'drop trigger if exists notifications_after_application_status_update on public.applications';
        execute 'create trigger notifications_after_application_insert after insert on public.applications for each row execute function public.notify_job_application()';
        execute 'create trigger notifications_after_application_status_update after update of status on public.applications for each row execute function public.notify_job_application()';
    else
        raise notice 'Application notifications skipped: apply the jobs and applications SQL, then rerun supabase/notifications.sql.';
    end if;

    if to_regclass('public.service_orders') is not null then
        execute 'drop trigger if exists notifications_after_service_order_insert on public.service_orders';
        execute 'drop trigger if exists notifications_after_service_order_update on public.service_orders';
        execute 'create trigger notifications_after_service_order_insert after insert on public.service_orders for each row execute function public.notify_service_order_update()';
        execute 'create trigger notifications_after_service_order_update after update of status on public.service_orders for each row execute function public.notify_service_order_update()';
    else
        raise notice 'Order notifications skipped: apply the service-order SQL, then rerun supabase/notifications.sql.';
    end if;

    if to_regclass('public.wallet_transactions') is not null then
        execute 'drop trigger if exists notifications_after_wallet_insert on public.wallet_transactions';
        execute 'drop trigger if exists notifications_after_wallet_update on public.wallet_transactions';
        execute 'create trigger notifications_after_wallet_insert after insert on public.wallet_transactions for each row execute function public.notify_wallet_transaction()';
        execute 'create trigger notifications_after_wallet_update after update of status, transaction_type on public.wallet_transactions for each row execute function public.notify_wallet_transaction()';
    else
        raise notice 'Wallet notifications skipped: apply the wallet SQL, then rerun supabase/notifications.sql.';
    end if;

    if to_regclass('public.referrals') is not null then
        execute 'drop trigger if exists notifications_after_referral_insert on public.referrals';
        execute 'drop trigger if exists notifications_after_referral_update on public.referrals';
        execute 'create trigger notifications_after_referral_insert after insert on public.referrals for each row execute function public.notify_referral_update()';
        execute 'create trigger notifications_after_referral_update after update of status, reward_amount_kobo on public.referrals for each row execute function public.notify_referral_update()';
    else
        raise notice 'Referral notifications skipped: apply supabase/referrals.sql, then rerun supabase/notifications.sql.';
    end if;

    if to_regclass('public.verification_requests') is not null then
        execute 'drop trigger if exists notifications_after_verification_decision on public.verification_requests';
        execute 'create trigger notifications_after_verification_decision after update of status on public.verification_requests for each row execute function public.notify_verification_decision()';
    else
        raise notice 'Verification notifications skipped: apply supabase/account-verification.sql, then rerun supabase/notifications.sql.';
    end if;
end;
$$;

do $$
begin
    if not exists (
        select 1
        from pg_publication
        where pubname = 'supabase_realtime'
    ) then
        raise exception 'The supabase_realtime publication is unavailable.';
    end if;

    if not exists (
        select 1
        from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = 'notifications'
    ) then
        execute 'alter publication supabase_realtime add table public.notifications';
    end if;
end;
$$;

commit;
