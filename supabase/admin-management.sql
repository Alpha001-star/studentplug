-- Secure admin controls and paid service-order settlement.

create table if not exists public.platform_settings (
    setting_key text primary key,
    setting_value numeric(5, 2) not null,
    updated_by uuid references auth.users(id) on delete set null,
    updated_at timestamptz not null default now(),
    constraint platform_settings_fee_range
        check (setting_key <> 'marketplace_fee_percent'
            or setting_value between 0 and 30)
);

insert into public.platform_settings (setting_key, setting_value)
values ('marketplace_fee_percent', 10)
on conflict (setting_key) do nothing;

create table if not exists public.admin_audit_logs (
    id uuid primary key default gen_random_uuid(),
    admin_id uuid not null references auth.users(id) on delete restrict,
    action text not null,
    target_type text,
    target_id uuid,
    details jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create table if not exists public.account_restrictions (
    user_id uuid primary key references auth.users(id) on delete cascade,
    is_active boolean not null default true,
    reason text not null,
    suspended_until timestamptz,
    suspended_by uuid not null references auth.users(id) on delete restrict,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint account_restrictions_reason_length
        check (length(btrim(reason)) between 3 and 500)
);

alter table public.jobs
    add column if not exists moderation_status text;

update public.jobs
set moderation_status = 'approved'
where moderation_status is null;

alter table public.jobs
    alter column moderation_status set default 'pending',
    alter column moderation_status set not null,
    add column if not exists moderation_note text,
    add column if not exists moderated_by uuid references auth.users(id) on delete set null,
    add column if not exists moderated_at timestamptz;

alter table public.jobs
    drop constraint if exists jobs_moderation_status_check;

alter table public.jobs
    add constraint jobs_moderation_status_check
    check (moderation_status in ('pending', 'under_review', 'approved', 'rejected'));

create index if not exists jobs_moderation_created_idx
    on public.jobs (moderation_status, created_at desc);

create table if not exists public.service_order_payment_intents (
    id uuid primary key default gen_random_uuid(),
    payment_reference text not null unique,
    buyer_id uuid not null references auth.users(id) on delete restrict,
    buyer_email text not null,
    seller_id uuid not null references auth.users(id) on delete restrict,
    service_id uuid not null references public.services(id) on delete restrict,
    requirements text not null,
    gross_amount_kobo bigint not null check (gross_amount_kobo >= 10000),
    commission_percent numeric(5, 2) not null
        check (commission_percent between 0 and 30),
    commission_amount_kobo bigint not null check (commission_amount_kobo >= 0),
    seller_net_kobo bigint not null check (seller_net_kobo > 0),
    revisions_allowed integer not null default 0
        check (revisions_allowed between 0 and 5),
    status text not null default 'initialized'
        check (status in ('initialized', 'settled')),
    order_id uuid unique references public.service_orders(id) on delete restrict,
    created_at timestamptz not null default now(),
    constraint service_order_intents_distinct_parties
        check (buyer_id <> seller_id),
    constraint service_order_intents_requirements_length
        check (length(btrim(requirements)) between 10 and 10000)
);

alter table public.service_order_payment_intents
    add column if not exists revisions_allowed integer not null default 0
    check (revisions_allowed between 0 and 5);

create table if not exists public.service_order_payments (
    id uuid primary key default gen_random_uuid(),
    order_id uuid not null unique references public.service_orders(id) on delete restrict,
    payment_reference text not null unique,
    buyer_id uuid not null references auth.users(id) on delete restrict,
    seller_id uuid not null references auth.users(id) on delete restrict,
    gross_amount_kobo bigint not null check (gross_amount_kobo >= 10000),
    commission_percent numeric(5, 2) not null
        check (commission_percent between 0 and 30),
    commission_amount_kobo bigint not null check (commission_amount_kobo >= 0),
    seller_net_kobo bigint not null check (seller_net_kobo > 0),
    status text not null default 'held'
        check (status in ('held', 'disputed', 'released')),
    created_at timestamptz not null default now(),
    released_at timestamptz,
    constraint service_order_payments_distinct_parties
        check (buyer_id <> seller_id)
);

create index if not exists service_order_payments_buyer_created_idx
    on public.service_order_payments (buyer_id, created_at desc);

create index if not exists service_order_payments_seller_created_idx
    on public.service_order_payments (seller_id, created_at desc);

create table if not exists public.platform_reports (
    id uuid primary key default gen_random_uuid(),
    reporter_id uuid not null references auth.users(id) on delete cascade,
    target_type text not null check (target_type in ('job', 'service')),
    target_id uuid not null,
    reason text not null check (length(btrim(reason)) between 3 and 200),
    details text check (details is null or length(details) <= 2000),
    status text not null default 'open'
        check (status in ('open', 'investigating', 'resolved', 'dismissed')),
    admin_notes text,
    reviewed_by uuid references auth.users(id) on delete set null,
    reviewed_at timestamptz,
    created_at timestamptz not null default now(),
    constraint platform_reports_one_per_reporter
        unique (reporter_id, target_type, target_id)
);

create index if not exists platform_reports_status_created_idx
    on public.platform_reports (status, created_at desc);

create table if not exists public.order_disputes (
    id uuid primary key default gen_random_uuid(),
    order_id uuid not null unique references public.service_orders(id) on delete restrict,
    reporter_id uuid not null references auth.users(id) on delete cascade,
    reason text not null check (length(btrim(reason)) between 3 and 200),
    details text check (details is null or length(details) <= 2000),
    status text not null default 'open'
        check (status in ('open', 'investigating', 'resolved', 'rejected')),
    resolution text,
    reviewed_by uuid references auth.users(id) on delete set null,
    reviewed_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists order_disputes_status_created_idx
    on public.order_disputes (status, created_at desc);

create or replace function public.is_current_user_active()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select not exists (
        select 1
        from public.account_restrictions as restriction
        where restriction.user_id = (select auth.uid())
          and restriction.is_active
          and (
              restriction.suspended_until is null
              or restriction.suspended_until > now()
          )
    );
$$;

alter function public.is_current_user_active() owner to postgres;
revoke all on function public.is_current_user_active() from public;
grant execute on function public.is_current_user_active() to anon, authenticated;

create or replace function public.user_can_report_content(
    target_kind text,
    target_uuid uuid,
    reporter_uuid uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select case target_kind
        when 'job' then exists (
            select 1
            from public.jobs
            where id = target_uuid
              and employer_id <> reporter_uuid
        )
        when 'service' then exists (
            select 1
            from public.services
            where id = target_uuid
              and seller_id <> reporter_uuid
        )
        else false
    end;
$$;

alter function public.user_can_report_content(text, uuid, uuid) owner to postgres;
revoke all on function public.user_can_report_content(text, uuid, uuid) from public, anon;
grant execute on function public.user_can_report_content(text, uuid, uuid) to authenticated;

create or replace function public.user_can_dispute_service_order(target_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.service_orders as service_order
        join public.service_order_payments as payment
          on payment.order_id = service_order.id
        where service_order.id = target_order_id
          and (service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid()))
          and service_order.status in ('pending', 'in_progress')
          and payment.status = 'held'
    );
$$;

alter function public.user_can_dispute_service_order(uuid) owner to postgres;
revoke all on function public.user_can_dispute_service_order(uuid) from public, anon;
grant execute on function public.user_can_dispute_service_order(uuid) to authenticated;

alter table public.platform_settings enable row level security;
alter table public.admin_audit_logs enable row level security;
alter table public.account_restrictions enable row level security;
alter table public.service_order_payment_intents enable row level security;
alter table public.service_order_payments enable row level security;
alter table public.platform_reports enable row level security;
alter table public.order_disputes enable row level security;

revoke all on public.platform_settings from public, anon, authenticated;
grant select on public.platform_settings to authenticated;
drop policy if exists "Admins can read platform settings" on public.platform_settings;
create policy "Admins can read platform settings"
on public.platform_settings
for select
to authenticated
using ((select public.is_current_user_admin()));

revoke all on public.admin_audit_logs from public, anon, authenticated;
grant select on public.admin_audit_logs to authenticated;
drop policy if exists "Admins can read audit logs" on public.admin_audit_logs;
create policy "Admins can read audit logs"
on public.admin_audit_logs
for select
to authenticated
using ((select public.is_current_user_admin()));

revoke all on public.account_restrictions from public, anon, authenticated;
grant select on public.account_restrictions to authenticated;
drop policy if exists "Admins can read account restrictions" on public.account_restrictions;
create policy "Admins can read account restrictions"
on public.account_restrictions
for select
to authenticated
using ((select public.is_current_user_admin()));

revoke all on public.service_order_payment_intents from public, anon, authenticated;
grant all on public.service_order_payment_intents to service_role;

revoke all on public.service_order_payments from public, anon, authenticated;
grant select on public.service_order_payments to authenticated;
grant all on public.service_order_payments to service_role;
drop policy if exists "Order parties can view service payments" on public.service_order_payments;
create policy "Order parties can view service payments"
on public.service_order_payments
for select
to authenticated
using (
    public.is_current_user_active()
    and (buyer_id = (select auth.uid()) or seller_id = (select auth.uid()))
);
drop policy if exists "Admins can view service payments" on public.service_order_payments;
create policy "Admins can view service payments"
on public.service_order_payments
for select
to authenticated
using ((select public.is_current_user_admin()));

revoke all on public.platform_reports from public, anon, authenticated;
grant select, insert on public.platform_reports to authenticated;
drop policy if exists "Reporters and admins can view reports" on public.platform_reports;
create policy "Reporters and admins can view reports"
on public.platform_reports
for select
to authenticated
using (
    reporter_id = (select auth.uid())
    or (select public.is_current_user_admin())
);
drop policy if exists "Active users can report content" on public.platform_reports;
create policy "Active users can report content"
on public.platform_reports
for insert
to authenticated
with check (
    reporter_id = (select auth.uid())
    and status = 'open'
    and admin_notes is null
    and reviewed_by is null
    and public.is_current_user_active()
    and public.user_can_report_content(target_type, target_id, reporter_id)
);

revoke all on public.order_disputes from public, anon, authenticated;
grant select, insert on public.order_disputes to authenticated;
drop policy if exists "Order parties and admins can view disputes" on public.order_disputes;
create policy "Order parties and admins can view disputes"
on public.order_disputes
for select
to authenticated
using (
    reporter_id = (select auth.uid())
    or exists (
        select 1
        from public.service_orders as service_order
        where service_order.id = order_disputes.order_id
          and (service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid()))
    )
    or (select public.is_current_user_admin())
);
drop policy if exists "Active order parties can open disputes" on public.order_disputes;
create policy "Active order parties can open disputes"
on public.order_disputes
for insert
to authenticated
with check (
    reporter_id = (select auth.uid())
    and status = 'open'
    and resolution is null
    and reviewed_by is null
    and public.is_current_user_active()
    and public.user_can_dispute_service_order(order_id)
);

-- Enforce active-account checks in existing user-facing row policies.
drop policy if exists "Users can view their own profile" on public.profiles;
create policy "Users can view their own profile"
on public.profiles
for select
to authenticated
using (id = (select auth.uid()) and public.is_current_user_active());

drop policy if exists "Employers can view profiles of applicants" on public.profiles;
create policy "Employers can view profiles of applicants"
on public.profiles
for select
to authenticated
using (
    public.is_current_user_active()
    and public.employer_can_view_applicant_profile(id)
);

drop policy if exists "Users can create their own profile" on public.profiles;
create policy "Users can create their own profile"
on public.profiles
for insert
to authenticated
with check (
    id = (select auth.uid())
    and role in ('student', 'employer')
    and public.is_current_user_active()
);

drop policy if exists "Users can update their own profile" on public.profiles;
create policy "Users can update their own profile"
on public.profiles
for update
to authenticated
using (id = (select auth.uid()) and public.is_current_user_active())
with check (
    id = (select auth.uid())
    and public.current_user_profile_role_matches(role)
    and public.is_current_user_active()
);

create or replace function public.application_job_exists(target_job_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.jobs
        where id = target_job_id
          and status = 'active'
          and moderation_status = 'approved'
    );
$$;

alter function public.application_job_exists(uuid) owner to postgres;
revoke all on function public.application_job_exists(uuid) from public;
grant execute on function public.application_job_exists(uuid) to authenticated;

drop policy if exists "Public can view jobs" on public.jobs;
create policy "Public can view approved active jobs"
on public.jobs
for select
to public
using (
    status = 'active'
    and moderation_status = 'approved'
    and (
        (select auth.uid()) is null
        or public.is_current_user_active()
    )
);
drop policy if exists "Employers can view own jobs" on public.jobs;
create policy "Employers can view own jobs"
on public.jobs
for select
to authenticated
using (employer_id = (select auth.uid()) and public.is_current_user_active());
drop policy if exists "Admins can view all jobs" on public.jobs;
create policy "Admins can view all jobs"
on public.jobs
for select
to authenticated
using ((select public.is_current_user_admin()));

drop policy if exists "Employers can insert own jobs" on public.jobs;
create policy "Employers can insert own jobs"
on public.jobs
for insert
to authenticated
with check (employer_id = (select auth.uid()) and public.is_current_user_active());
drop policy if exists "Employers can update own jobs" on public.jobs;
create policy "Employers can update own jobs"
on public.jobs
for update
to authenticated
using (employer_id = (select auth.uid()) and public.is_current_user_active())
with check (employer_id = (select auth.uid()) and public.is_current_user_active());
drop policy if exists "Employers can delete own jobs" on public.jobs;
create policy "Employers can delete own jobs"
on public.jobs
for delete
to authenticated
using (employer_id = (select auth.uid()) and public.is_current_user_active());

drop policy if exists "Students can view their own applications" on public.applications;
create policy "Students can view their own applications"
on public.applications
for select
to authenticated
using (student_id = (select auth.uid()) and public.is_current_user_active());
drop policy if exists "Employers can view applications for their jobs" on public.applications;
create policy "Employers can view applications for their jobs"
on public.applications
for select
to authenticated
using (public.is_current_user_active() and public.is_application_job_owner(job_id));
drop policy if exists "Students can submit their own applications" on public.applications;
create policy "Students can submit their own applications"
on public.applications
for insert
to authenticated
with check (
    student_id = (select auth.uid())
    and public.is_current_user_active()
    and public.application_job_exists(job_id)
);
drop policy if exists "Employers can update applications for their jobs" on public.applications;
create policy "Employers can update applications for their jobs"
on public.applications
for update
to authenticated
using (public.is_current_user_active() and public.is_application_job_owner(job_id))
with check (public.is_current_user_active() and public.is_application_job_owner(job_id));

drop policy if exists "Anyone can view active services" on public.services;
create policy "Anyone can view active services"
on public.services
for select
to authenticated
using (
    public.is_current_user_active()
    and (status = 'active' or seller_id = (select auth.uid()))
);
drop policy if exists "Sellers can publish their own services" on public.services;
create policy "Sellers can publish their own services"
on public.services
for insert
to authenticated
with check (seller_id = (select auth.uid()) and public.is_current_user_active());
drop policy if exists "Sellers can update their own services" on public.services;
create policy "Sellers can update their own services"
on public.services
for update
to authenticated
using (seller_id = (select auth.uid()) and public.is_current_user_active())
with check (seller_id = (select auth.uid()) and public.is_current_user_active());

drop policy if exists "Buyers and sellers can view their orders" on public.service_orders;
create policy "Buyers and sellers can view their orders"
on public.service_orders
for select
to authenticated
using (
    public.is_current_user_active()
    and (buyer_id = (select auth.uid()) or seller_id = (select auth.uid()))
);
drop policy if exists "Admins can view all service orders" on public.service_orders;
create policy "Admins can view all service orders"
on public.service_orders
for select
to authenticated
using ((select public.is_current_user_admin()));
drop policy if exists "Buyers can place orders for active services" on public.service_orders;
create policy "Buyers can place orders for active services"
on public.service_orders
for insert
to authenticated
with check (
    buyer_id = (select auth.uid())
    and buyer_id <> seller_id
    and status = 'pending'
    and public.is_current_user_active()
    and exists (
        select 1
        from public.services as service
        where service.id = service_orders.service_id
          and service.seller_id = service_orders.seller_id
          and service.status = 'active'
          and service.price = service_orders.price
          and service.revisions = service_orders.revisions_allowed
    )
);
drop policy if exists "Buyers and sellers can update their orders" on public.service_orders;
create policy "Buyers and sellers can update their orders"
on public.service_orders
for update
to authenticated
using (
    public.is_current_user_active()
    and (buyer_id = (select auth.uid()) or seller_id = (select auth.uid()))
)
with check (
    public.is_current_user_active()
    and (buyer_id = (select auth.uid()) or seller_id = (select auth.uid()))
);
revoke update on public.service_orders from anon, authenticated;
grant update (status) on public.service_orders to authenticated;

drop policy if exists "Users can view their wallet transactions" on public.wallet_transactions;
create policy "Users can view their wallet transactions"
on public.wallet_transactions
for select
to authenticated
using (user_id = (select auth.uid()) and public.is_current_user_active());
drop policy if exists "Users can view their withdrawal requests" on public.withdrawal_requests;
create policy "Users can view their withdrawal requests"
on public.withdrawal_requests
for select
to authenticated
using (user_id = (select auth.uid()) and public.is_current_user_active());

create or replace function public.guard_job_moderation_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if tg_op = 'INSERT' then
        if not public.is_current_user_admin() then
            new.moderation_status := 'pending';
            new.moderation_note := null;
            new.moderated_by := null;
            new.moderated_at := null;
        end if;
        return new;
    end if;

    if new.moderation_status is distinct from old.moderation_status then
        if not public.is_current_user_admin() then
            raise exception 'Only an administrator can change job moderation.';
        end if;
        new.moderated_by := (select auth.uid());
        new.moderated_at := now();
    end if;

    return new;
end;
$$;

alter function public.guard_job_moderation_changes() owner to postgres;
revoke all on function public.guard_job_moderation_changes() from public;

drop trigger if exists guard_job_moderation_changes on public.jobs;
create trigger guard_job_moderation_changes
before insert or update of moderation_status on public.jobs
for each row
execute function public.guard_job_moderation_changes();

create or replace function public.admin_update_platform_fee(p_percentage numeric)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_percentage is null
        or p_percentage < 0
        or p_percentage > 30
        or p_percentage * 2 <> trunc(p_percentage * 2)
    then
        raise exception 'Commission must be between 0%% and 30%% in 0.5%% increments.';
    end if;

    insert into public.platform_settings (
        setting_key,
        setting_value,
        updated_by,
        updated_at
    )
    values ('marketplace_fee_percent', p_percentage, (select auth.uid()), now())
    on conflict (setting_key) do update
        set setting_value = excluded.setting_value,
            updated_by = excluded.updated_by,
            updated_at = excluded.updated_at;

    insert into public.admin_audit_logs (admin_id, action, target_type, details)
    values (
        (select auth.uid()),
        'platform_fee_updated',
        'platform_setting',
        jsonb_build_object('marketplace_fee_percent', p_percentage)
    );

    return p_percentage;
end;
$$;

alter function public.admin_update_platform_fee(numeric) owner to postgres;
revoke all on function public.admin_update_platform_fee(numeric) from public, anon;
grant execute on function public.admin_update_platform_fee(numeric) to authenticated;

create or replace function public.admin_suspend_user(
    p_user_id uuid,
    p_reason text,
    p_suspended_until timestamptz
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    target_role text;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_user_id is null or p_user_id = (select auth.uid()) then
        raise exception 'You cannot suspend your own account.';
    end if;

    if p_reason is null or length(btrim(p_reason)) not between 3 and 500 then
        raise exception 'Provide a suspension reason between 3 and 500 characters.';
    end if;

    if p_suspended_until is not null and p_suspended_until <= now() then
        raise exception 'Suspension end time must be in the future.';
    end if;

    select role into target_role
    from public.profiles
    where id = p_user_id;

    if not found then
        raise exception 'User profile was not found.';
    end if;

    if target_role = 'admin' then
        raise exception 'Administrator accounts cannot be suspended here.';
    end if;

    insert into public.account_restrictions (
        user_id,
        is_active,
        reason,
        suspended_until,
        suspended_by,
        created_at,
        updated_at
    )
    values (
        p_user_id,
        true,
        btrim(p_reason),
        p_suspended_until,
        (select auth.uid()),
        now(),
        now()
    )
    on conflict (user_id) do update
        set is_active = true,
            reason = excluded.reason,
            suspended_until = excluded.suspended_until,
            suspended_by = excluded.suspended_by,
            updated_at = now();

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'user_suspended',
        'user',
        p_user_id,
        jsonb_build_object('reason', btrim(p_reason), 'suspended_until', p_suspended_until)
    );
end;
$$;

alter function public.admin_suspend_user(uuid, text, timestamptz) owner to postgres;
revoke all on function public.admin_suspend_user(uuid, text, timestamptz) from public, anon;
grant execute on function public.admin_suspend_user(uuid, text, timestamptz) to authenticated;

create or replace function public.admin_restore_user(p_user_id uuid)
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

    if p_user_id is null or p_user_id = (select auth.uid()) then
        raise exception 'Invalid account to restore.';
    end if;

    if exists (
        select 1 from public.profiles
        where id = p_user_id and role = 'admin'
    ) then
        raise exception 'Administrator accounts cannot be restored here.';
    end if;

    update public.account_restrictions
    set is_active = false,
        updated_at = now()
    where user_id = p_user_id
      and is_active;

    get diagnostics changed_count = row_count;

    if changed_count > 0 then
        insert into public.admin_audit_logs (admin_id, action, target_type, target_id)
        values ((select auth.uid()), 'user_restored', 'user', p_user_id);
    end if;

    return changed_count > 0;
end;
$$;

alter function public.admin_restore_user(uuid) owner to postgres;
revoke all on function public.admin_restore_user(uuid) from public, anon;
grant execute on function public.admin_restore_user(uuid) to authenticated;

create or replace function public.admin_review_job(
    p_job_id uuid,
    p_decision text,
    p_note text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_decision not in ('approved', 'under_review', 'rejected') then
        raise exception 'Invalid job moderation decision.';
    end if;

    if p_note is not null and length(p_note) > 2000 then
        raise exception 'Moderation notes cannot exceed 2000 characters.';
    end if;

    update public.jobs
    set moderation_status = p_decision,
        moderation_note = nullif(btrim(coalesce(p_note, '')), '')
    where id = p_job_id;

    if not found then
        raise exception 'Job was not found.';
    end if;

    insert into public.admin_audit_logs (admin_id, action, target_type, target_id, details)
    values (
        (select auth.uid()),
        'job_moderated',
        'job',
        p_job_id,
        jsonb_build_object('decision', p_decision, 'note', p_note)
    );
end;
$$;

alter function public.admin_review_job(uuid, text, text) owner to postgres;
revoke all on function public.admin_review_job(uuid, text, text) from public, anon;
grant execute on function public.admin_review_job(uuid, text, text) to authenticated;

create or replace function public.admin_resolve_report(
    p_report_id uuid,
    p_status text,
    p_notes text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_status not in ('investigating', 'resolved', 'dismissed') then
        raise exception 'Invalid report status.';
    end if;

    if p_notes is not null and length(p_notes) > 2000 then
        raise exception 'Administrative notes cannot exceed 2000 characters.';
    end if;

    update public.platform_reports
    set status = p_status,
        admin_notes = nullif(btrim(coalesce(p_notes, '')), ''),
        reviewed_by = (select auth.uid()),
        reviewed_at = now()
    where id = p_report_id;

    if not found then
        raise exception 'Report was not found.';
    end if;

    insert into public.admin_audit_logs (admin_id, action, target_type, target_id, details)
    values (
        (select auth.uid()),
        'report_updated',
        'report',
        p_report_id,
        jsonb_build_object('status', p_status, 'notes', p_notes)
    );
end;
$$;

alter function public.admin_resolve_report(uuid, text, text) owner to postgres;
revoke all on function public.admin_resolve_report(uuid, text, text) from public, anon;
grant execute on function public.admin_resolve_report(uuid, text, text) to authenticated;

create or replace function public.admin_resolve_dispute(
    p_dispute_id uuid,
    p_status text,
    p_resolution text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    related_order_id uuid;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if p_status not in ('investigating', 'resolved', 'rejected') then
        raise exception 'Invalid dispute status.';
    end if;

    if p_resolution is null or length(btrim(p_resolution)) not between 3 and 2000 then
        raise exception 'Enter a resolution note between 3 and 2000 characters.';
    end if;

    update public.order_disputes
    set status = p_status,
        resolution = btrim(p_resolution),
        reviewed_by = (select auth.uid()),
        reviewed_at = now(),
        updated_at = now()
    where id = p_dispute_id
    returning order_id into related_order_id;

    if not found then
        raise exception 'Dispute was not found.';
    end if;

    if p_status in ('resolved', 'rejected') then
        update public.service_order_payments
        set status = 'held'
        where order_id = related_order_id
          and status = 'disputed';
    end if;

    insert into public.admin_audit_logs (admin_id, action, target_type, target_id, details)
    values (
        (select auth.uid()),
        'dispute_updated',
        'dispute',
        p_dispute_id,
        jsonb_build_object('status', p_status, 'resolution', p_resolution)
    );
end;
$$;

alter function public.admin_resolve_dispute(uuid, text, text) owner to postgres;
revoke all on function public.admin_resolve_dispute(uuid, text, text) from public, anon;
grant execute on function public.admin_resolve_dispute(uuid, text, text) to authenticated;

create or replace function public.create_service_order_payment_intent(
    p_service_id uuid,
    p_buyer_id uuid,
    p_buyer_email text,
    p_requirements text,
    p_reference text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    service_row public.services%rowtype;
    fee_percent numeric(5, 2);
    amount_kobo bigint;
    fee_kobo bigint;
    seller_net bigint;
begin
    if p_buyer_id is null
        or p_service_id is null
        or p_buyer_email is null
        or length(btrim(p_buyer_email)) < 3
        or p_reference !~ '^SP-[a-zA-Z0-9-]{1,90}$'
        or p_requirements is null
        or length(btrim(p_requirements)) not between 10 and 10000
    then
        raise exception 'Invalid service-order checkout details.';
    end if;

    if exists (
        select 1 from public.account_restrictions as restriction
        where restriction.user_id = p_buyer_id
          and restriction.is_active
          and (
              restriction.suspended_until is null
              or restriction.suspended_until > now()
          )
    ) then
        raise exception 'This account is suspended.';
    end if;

    select * into service_row
    from public.services
    where id = p_service_id and status = 'active'
    for share;

    if not found then
        raise exception 'This service is no longer available.';
    end if;

    if service_row.seller_id = p_buyer_id then
        raise exception 'You cannot order your own service.';
    end if;

    if exists (
        select 1 from public.account_restrictions as restriction
        where restriction.user_id = service_row.seller_id
          and restriction.is_active
          and (
              restriction.suspended_until is null
              or restriction.suspended_until > now()
          )
    ) then
        raise exception 'This seller is currently unavailable.';
    end if;

    amount_kobo := round(service_row.price * 100)::bigint;
    if amount_kobo < 10000 then
        raise exception 'The service price is below the minimum payment.';
    end if;

    select setting_value into fee_percent
    from public.platform_settings
    where setting_key = 'marketplace_fee_percent';

    fee_percent := coalesce(fee_percent, 10);
    fee_kobo := round(amount_kobo * fee_percent / 100)::bigint;
    seller_net := amount_kobo - fee_kobo;

    insert into public.service_order_payment_intents (
        payment_reference,
        buyer_id,
        buyer_email,
        seller_id,
        service_id,
        requirements,
        gross_amount_kobo,
        commission_percent,
        commission_amount_kobo,
        seller_net_kobo,
        revisions_allowed
    )
    values (
        p_reference,
        p_buyer_id,
        lower(btrim(p_buyer_email)),
        service_row.seller_id,
        service_row.id,
        btrim(p_requirements),
        amount_kobo,
        fee_percent,
        fee_kobo,
        seller_net,
        service_row.revisions
    );

    return jsonb_build_object(
        'amount_kobo', amount_kobo,
        'seller_id', service_row.seller_id,
        'commission_percent', fee_percent
    );
end;
$$;

alter function public.create_service_order_payment_intent(uuid, uuid, text, text, text) owner to postgres;
revoke all on function public.create_service_order_payment_intent(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.create_service_order_payment_intent(uuid, uuid, text, text, text) to service_role;

create or replace function public.record_service_order_payment(
    p_reference text,
    p_buyer_id uuid,
    p_amount_kobo bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    intent public.service_order_payment_intents%rowtype;
    created_order_id uuid;
begin
    if p_reference is null or p_amount_kobo is null then
        raise exception 'Invalid service payment verification details.';
    end if;

    select * into intent
    from public.service_order_payment_intents
    where payment_reference = p_reference
    for update;

    if not found
        or intent.buyer_id <> p_buyer_id
        or intent.gross_amount_kobo <> p_amount_kobo
    then
        raise exception 'Payment does not match an active service-order checkout.';
    end if;

    if intent.status = 'settled' then
        return jsonb_build_object(
            'order_id', intent.order_id,
            'already_recorded', true
        );
    end if;

    insert into public.service_orders (
        service_id,
        buyer_id,
        seller_id,
        price,
        requirements,
        revisions_allowed,
        status
    )
    values (
        intent.service_id,
        intent.buyer_id,
        intent.seller_id,
        intent.gross_amount_kobo::numeric / 100,
        intent.requirements,
        intent.revisions_allowed,
        'pending'
    )
    returning id into created_order_id;

    insert into public.service_order_payments (
        order_id,
        payment_reference,
        buyer_id,
        seller_id,
        gross_amount_kobo,
        commission_percent,
        commission_amount_kobo,
        seller_net_kobo,
        status
    )
    values (
        created_order_id,
        intent.payment_reference,
        intent.buyer_id,
        intent.seller_id,
        intent.gross_amount_kobo,
        intent.commission_percent,
        intent.commission_amount_kobo,
        intent.seller_net_kobo,
        'held'
    );

    update public.service_order_payment_intents
    set status = 'settled',
        order_id = created_order_id
    where id = intent.id;

    return jsonb_build_object(
        'order_id', created_order_id,
        'already_recorded', false
    );
end;
$$;

alter function public.record_service_order_payment(text, uuid, bigint) owner to postgres;
revoke all on function public.record_service_order_payment(text, uuid, bigint) from public, anon, authenticated;
grant execute on function public.record_service_order_payment(text, uuid, bigint) to service_role;

create or replace function public.validate_service_order_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    payment_status text;
    open_dispute boolean;
    delivery_exists boolean;
begin
    if new.status = old.status then
        return new;
    end if;

    if not public.is_current_user_active() then
        raise exception 'This account is suspended.';
    end if;

    select payment.status into payment_status
    from public.service_order_payments as payment
    where payment.order_id = old.id;

    select exists (
        select 1
        from public.order_disputes as dispute
        where dispute.order_id = old.id
          and dispute.status in ('open', 'investigating')
    ) into open_dispute;

    select exists (
        select 1
        from public.service_order_deliveries as delivery
        where delivery.order_id = old.id
          and delivery.seller_id = old.seller_id
          and delivery.revision_number = new.revisions_used
    ) into delivery_exists;

    if (select auth.uid()) = old.seller_id
        and old.status = 'pending'
        and new.status = 'in_progress'
        and payment_status = 'held'
        and not open_dispute
    then
        return new;
    end if;

    if ((select auth.uid()) = old.seller_id or (select auth.uid()) = old.buyer_id)
        and old.status = 'pending'
        and new.status = 'cancelled'
        and payment_status is null
    then
        return new;
    end if;

    if (select auth.uid()) = old.buyer_id
        and old.status = 'submitted'
        and new.status = 'revision_requested'
        and payment_status = 'held'
        and not open_dispute
        and new.revisions_used = old.revisions_used + 1
        and new.revisions_used <= new.revisions_allowed
        and new.revision_request is not null
        and length(btrim(new.revision_request)) between 3 and 2000
    then
        return new;
    end if;

    if (select auth.uid()) = old.seller_id
        and old.status in ('in_progress', 'revision_requested')
        and new.status = 'submitted'
        and payment_status = 'held'
        and delivery_exists
        and not open_dispute
        and new.revisions_used = old.revisions_used
        and new.revision_request is null
    then
        return new;
    end if;

    if (select auth.uid()) = old.buyer_id
        and old.status = 'submitted'
        and new.status = 'completed'
        and payment_status = 'held'
        and not open_dispute
    then
        return new;
    end if;

    raise exception 'This order status change is not allowed.';
end;
$$;

alter function public.validate_service_order_status_change() owner to postgres;
revoke all on function public.validate_service_order_status_change() from public;

drop trigger if exists validate_service_order_status_change on public.service_orders;
create trigger validate_service_order_status_change
before update of status on public.service_orders
for each row
execute function public.validate_service_order_status_change();

create or replace function public.release_service_order_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    payment public.service_order_payments%rowtype;
    ledger_reference text;
begin
    if old.status <> 'completed' and new.status = 'completed' then
        update public.service_order_payments
        set status = 'released',
            released_at = now()
        where order_id = new.id
          and status = 'held'
        returning * into payment;

        if not found then
            raise exception 'A held service payment is required before completion.';
        end if;

        ledger_reference := 'SOP-' || new.id::text;

        insert into public.wallet_transactions (
            user_id,
            transaction_type,
            category,
            amount_kobo,
            description,
            status,
            payment_reference
        )
        values (
            payment.seller_id,
            'credit',
            'service_order_payment',
            payment.seller_net_kobo,
            'Completed service order payment',
            'posted',
            ledger_reference
        )
        on conflict (payment_reference) do nothing;

        if not found and not exists (
            select 1
            from public.wallet_transactions
            where payment_reference = ledger_reference
              and user_id = payment.seller_id
              and transaction_type = 'credit'
              and category = 'service_order_payment'
              and amount_kobo = payment.seller_net_kobo
              and status = 'posted'
        ) then
            raise exception 'Seller wallet credit could not be recorded safely.';
        end if;
    end if;

    return new;
end;
$$;

alter function public.release_service_order_payment() owner to postgres;
revoke all on function public.release_service_order_payment() from public;

drop trigger if exists release_service_order_payment on public.service_orders;
create trigger release_service_order_payment
after update of status on public.service_orders
for each row
execute function public.release_service_order_payment();

create or replace function public.mark_disputed_service_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    update public.service_order_payments
    set status = 'disputed'
    where order_id = new.order_id
      and status = 'held';

    if not found then
        raise exception 'A held service payment is required to open a dispute.';
    end if;

    return new;
end;
$$;

alter function public.mark_disputed_service_payment() owner to postgres;
revoke all on function public.mark_disputed_service_payment() from public;

drop trigger if exists mark_disputed_service_payment on public.order_disputes;
create trigger mark_disputed_service_payment
after insert on public.order_disputes
for each row
execute function public.mark_disputed_service_payment();

-- Prevent restricted sessions from continuing to use protected uploads.
drop policy if exists "Students and employers can view CVs" on storage.objects;
create policy "Students and employers can view CVs"
on storage.objects
for select
to authenticated
using (
    public.is_current_user_active()
    and bucket_id = 'student-cvs'
    and (
        (storage.foldername(name))[1] = (select auth.uid())::text
        or exists (
            select 1
            from public.applications as application
            join public.jobs as job on job.id = application.job_id
            where application.cv_url = objects.name
              and job.employer_id = (select auth.uid())
        )
    )
);

drop policy if exists "Students can upload CVs to their own folder" on storage.objects;
create policy "Students can upload CVs to their own folder"
on storage.objects
for insert
to authenticated
with check (
    public.is_current_user_active()
    and bucket_id = 'student-cvs'
    and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Students upload their own CVs" on storage.objects;
create policy "Students upload their own CVs"
on storage.objects
for insert
to authenticated
with check (
    public.is_current_user_active()
    and bucket_id = 'student-cvs'
    and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Students delete their own CVs" on storage.objects;
create policy "Students delete their own CVs"
on storage.objects
for delete
to authenticated
using (
    public.is_current_user_active()
    and bucket_id = 'student-cvs'
    and (storage.foldername(name))[1] = (select auth.uid())::text
);

insert into storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
values (
    'profile-photos',
    'profile-photos',
    true,
    2097152,
    array['image/jpeg','image/png','image/webp']
)
on conflict (id) do update
set
    public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Students upload their own profile photos" on storage.objects;
drop policy if exists "Students update their own profile photos" on storage.objects;
drop policy if exists "Students delete their own profile photos" on storage.objects;

drop policy if exists "Users upload their own profile photos" on storage.objects;
create policy "Users upload their own profile photos"
on storage.objects
for insert
to authenticated
with check (
    public.is_current_user_active()
    and bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Users update their own profile photos" on storage.objects;
create policy "Users update their own profile photos"
on storage.objects
for update
to authenticated
using (
    public.is_current_user_active()
    and bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
)
with check (
    public.is_current_user_active()
    and bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Users delete their own profile photos" on storage.objects;
create policy "Users delete their own profile photos"
on storage.objects
for delete
to authenticated
using (
    public.is_current_user_active()
    and bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
);
