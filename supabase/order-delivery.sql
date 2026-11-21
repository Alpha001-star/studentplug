-- Add private deliveries and a capped buyer revision loop before payment release.

begin;

alter table public.service_order_payment_intents
    add column if not exists revisions_allowed integer not null default 0
    check (revisions_allowed between 0 and 5);

alter table public.service_orders
    drop constraint if exists service_orders_status_check;

alter table public.service_orders
    add constraint service_orders_status_check
    check (status in ('pending', 'in_progress', 'submitted', 'revision_requested', 'completed', 'cancelled'));

alter table public.service_orders
    add column if not exists revisions_allowed integer not null default 0
    check (revisions_allowed between 0 and 5);

alter table public.service_orders
    add column if not exists revisions_used integer not null default 0
    check (revisions_used between 0 and 5);

alter table public.service_orders
    add column if not exists revision_request text;

alter table public.service_orders
    drop constraint if exists service_orders_revision_count_check;

alter table public.service_orders
    add constraint service_orders_revision_count_check
    check (revisions_used <= revisions_allowed);

alter table public.service_orders
    drop constraint if exists service_orders_revision_request_length;

alter table public.service_orders
    add constraint service_orders_revision_request_length
    check (revision_request is null or length(btrim(revision_request)) between 3 and 2000);

create table if not exists public.service_order_deliveries (
    id uuid primary key default gen_random_uuid(),
    order_id uuid not null references public.service_orders(id) on delete restrict,
    seller_id uuid not null references auth.users(id) on delete restrict,
    revision_number integer not null default 0 check (revision_number >= 0),
    message text not null
        check (length(btrim(message)) between 3 and 5000),
    file_paths text[] not null default '{}'::text[]
        check (cardinality(file_paths) <= 5),
    created_at timestamptz not null default now()
);

alter table public.service_order_deliveries
    drop constraint if exists service_order_deliveries_order_id_key;

alter table public.service_order_deliveries
    add column if not exists revision_number integer not null default 0
    check (revision_number >= 0);

create unique index if not exists service_order_deliveries_order_revision_idx
    on public.service_order_deliveries (order_id, revision_number);

alter table public.service_order_deliveries enable row level security;
revoke all on public.service_order_deliveries from public, anon, authenticated;
grant select on public.service_order_deliveries to authenticated;

drop policy if exists "Order parties and admins can view deliveries"
    on public.service_order_deliveries;
create policy "Order parties and admins can view deliveries"
on public.service_order_deliveries
for select
to authenticated
using (
    public.is_current_user_active()
    and (
        (select public.is_current_user_admin())
        or exists (
            select 1
            from public.service_orders as service_order
            where service_order.id = service_order_deliveries.order_id
              and (
                  service_order.buyer_id = (select auth.uid())
                  or service_order.seller_id = (select auth.uid())
              )
        )
    )
);

insert into storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
values (
    'service-order-deliveries',
    'service-order-deliveries',
    false,
    10485760,
    array[
        'application/pdf',
        'application/msword',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'application/zip',
        'application/x-zip-compressed',
        'text/plain',
        'text/csv',
        'image/jpeg',
        'image/png',
        'image/webp'
    ]::text[]
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Sellers can upload files for active paid orders"
    on storage.objects;
create policy "Sellers can upload files for active paid orders"
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'service-order-deliveries'
    and public.is_current_user_active()
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (
        select 1
        from public.service_orders as service_order
        join public.service_order_payments as payment
          on payment.order_id = service_order.id
        where service_order.id::text = (storage.foldername(name))[1]
          and service_order.seller_id = (select auth.uid())
          and service_order.status in ('in_progress', 'revision_requested')
          and payment.status = 'held'
          and not exists (
              select 1
              from public.order_disputes as dispute
              where dispute.order_id = service_order.id
                and dispute.status in ('open', 'investigating')
          )
    )
);

drop policy if exists "Order parties can download submitted delivery files"
    on storage.objects;
create policy "Order parties can download submitted delivery files"
on storage.objects
for select
to authenticated
using (
    bucket_id = 'service-order-deliveries'
    and public.is_current_user_active()
    and exists (
        select 1
        from public.service_order_deliveries as delivery
        join public.service_orders as service_order
          on service_order.id = delivery.order_id
        where name = any(delivery.file_paths)
          and (
              service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

drop policy if exists "Sellers can remove unsubmitted delivery files"
    on storage.objects;
create policy "Sellers can remove unsubmitted delivery files"
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'service-order-deliveries'
    and public.is_current_user_active()
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (
        select 1
        from public.service_orders as service_order
        where service_order.id::text = (storage.foldername(name))[1]
          and service_order.seller_id = (select auth.uid())
          and service_order.status in ('in_progress', 'revision_requested')
          and not exists (
              select 1
              from public.service_order_deliveries as delivery
              where name = any(delivery.file_paths)
          )
    )
);

create or replace function public.submit_service_order_delivery(
    p_order_id uuid,
    p_message text,
    p_file_paths text[] default '{}'::text[]
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    service_order public.service_orders%rowtype;
    delivery_id uuid;
    file_paths text[] := coalesce(p_file_paths, '{}'::text[]);
    stored_file_count integer;
begin
    if (select auth.uid()) is null then
        raise exception 'Sign in before submitting delivery.';
    end if;

    if not public.is_current_user_active() then
        raise exception 'This account is suspended.';
    end if;

    if p_order_id is null
        or p_message is null
        or length(btrim(p_message)) not between 3 and 5000
        or cardinality(file_paths) > 5
    then
        raise exception 'Enter a delivery note and attach no more than five files.';
    end if;

    if cardinality(file_paths) <> (
        select count(distinct requested.path)::integer
        from unnest(file_paths) as requested(path)
    ) then
        raise exception 'The same delivery file cannot be attached more than once.';
    end if;

    select * into service_order
    from public.service_orders
    where id = p_order_id
    for update;

    if not found
        or service_order.seller_id <> (select auth.uid())
        or service_order.status not in ('in_progress', 'revision_requested')
    then
        raise exception 'Only the seller can submit delivery for an active order.';
    end if;

    if not exists (
        select 1
        from public.service_order_payments as payment
        where payment.order_id = p_order_id
          and payment.status = 'held'
    ) or exists (
        select 1
        from public.order_disputes as dispute
        where dispute.order_id = p_order_id
          and dispute.status in ('open', 'investigating')
    ) then
        raise exception 'Delivery cannot be submitted while payment is not held or a dispute is open.';
    end if;

    if cardinality(file_paths) > 0 then
        select count(*)::integer into stored_file_count
        from unnest(file_paths) as requested(path)
        join storage.objects as object
          on object.bucket_id = 'service-order-deliveries'
         and object.name = requested.path
        where (storage.foldername(object.name))[1] = p_order_id::text
          and (storage.foldername(object.name))[2] = (select auth.uid())::text;

        if stored_file_count <> cardinality(file_paths) then
            raise exception 'One or more delivery files are missing or do not belong to this order.';
        end if;
    end if;

    insert into public.service_order_deliveries (
        order_id,
        seller_id,
        revision_number,
        message,
        file_paths
    )
    values (
        p_order_id,
        (select auth.uid()),
        service_order.revisions_used,
        btrim(p_message),
        file_paths
    )
    returning id into delivery_id;

    update public.service_orders
    set status = 'submitted',
        revision_request = null
    where id = p_order_id;

    return delivery_id;
end;
$$;

alter function public.submit_service_order_delivery(uuid, text, text[]) owner to postgres;
revoke all on function public.submit_service_order_delivery(uuid, text, text[]) from public, anon;
grant execute on function public.submit_service_order_delivery(uuid, text, text[]) to authenticated;

create or replace function public.request_service_order_revision(
    p_order_id uuid,
    p_message text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    service_order public.service_orders%rowtype;
    next_revision integer;
begin
    if (select auth.uid()) is null then
        raise exception 'Sign in before requesting a revision.';
    end if;

    if not public.is_current_user_active() then
        raise exception 'This account is suspended.';
    end if;

    if p_order_id is null
        or p_message is null
        or length(btrim(p_message)) not between 3 and 2000
    then
        raise exception 'Describe the requested changes in 3 to 2,000 characters.';
    end if;

    select * into service_order
    from public.service_orders
    where id = p_order_id
    for update;

    if not found
        or service_order.buyer_id <> (select auth.uid())
        or service_order.status <> 'submitted'
        or service_order.revisions_used >= service_order.revisions_allowed
    then
        raise exception 'This order is not eligible for another revision request.';
    end if;

    if not exists (
        select 1
        from public.service_order_payments as payment
        where payment.order_id = p_order_id
          and payment.status = 'held'
    ) or exists (
        select 1
        from public.order_disputes as dispute
        where dispute.order_id = p_order_id
          and dispute.status in ('open', 'investigating')
    ) then
        raise exception 'A revision cannot be requested while payment is not held or a dispute is open.';
    end if;

    next_revision := service_order.revisions_used + 1;
    update public.service_orders
    set status = 'revision_requested',
        revisions_used = next_revision,
        revision_request = btrim(p_message)
    where id = p_order_id;

    return next_revision;
end;
$$;

alter function public.request_service_order_revision(uuid, text) owner to postgres;
revoke all on function public.request_service_order_revision(uuid, text) from public, anon;
grant execute on function public.request_service_order_revision(uuid, text) to authenticated;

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
          and (
              service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
          )
          and service_order.status in ('pending', 'in_progress', 'submitted', 'revision_requested')
          and payment.status = 'held'
    );
$$;

alter function public.user_can_dispute_service_order(uuid) owner to postgres;
revoke all on function public.user_can_dispute_service_order(uuid) from public, anon;
grant execute on function public.user_can_dispute_service_order(uuid) to authenticated;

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

commit;
