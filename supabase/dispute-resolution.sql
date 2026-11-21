begin;

alter table public.order_disputes
    add column if not exists resolution_type text,
    add column if not exists resolution_note text;

alter table public.order_disputes
    drop constraint if exists order_disputes_status_check;
alter table public.order_disputes
    add constraint order_disputes_status_check
    check (status in (
        'open',
        'investigating',
        'under_review',
        'awaiting_response',
        'resolved',
        'rejected'
    ));

alter table public.order_disputes
    drop constraint if exists order_disputes_resolution_type_check;
alter table public.order_disputes
    add constraint order_disputes_resolution_type_check
    check (
        resolution_type is null
        or resolution_type in (
            'buyer_favoured',
            'seller_favoured',
            'mutual_agreement',
            'no_action'
        )
    );

alter table public.order_disputes
    drop constraint if exists order_disputes_resolution_note_check;
alter table public.order_disputes
    add constraint order_disputes_resolution_note_check
    check (
        resolution_note is null
        or length(resolution_note) <= 3000
    );

create table if not exists public.dispute_messages (
    id uuid primary key default gen_random_uuid(),
    dispute_id uuid not null references public.order_disputes(id) on delete cascade,
    sender_id uuid not null references auth.users(id) on delete cascade,
    message text not null check (length(btrim(message)) between 1 and 5000),
    is_admin boolean not null default false,
    evidence_paths text[] not null default array[]::text[]
        check (cardinality(evidence_paths) <= 10),
    created_at timestamptz not null default now()
);

create index if not exists dispute_messages_dispute_created_idx
    on public.dispute_messages (dispute_id, created_at);

alter table public.dispute_messages enable row level security;
revoke all on public.dispute_messages from public, anon, authenticated;
grant select, insert on public.dispute_messages to authenticated;

drop policy if exists "Dispute parties and admins can view dispute messages"
    on public.dispute_messages;
create policy "Dispute parties and admins can view dispute messages"
on public.dispute_messages
for select
to authenticated
using (
    public.is_current_user_active()
    and exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = dispute_messages.dispute_id
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

drop policy if exists "Dispute parties and admins can send dispute messages"
    on public.dispute_messages;
create policy "Dispute parties and admins can send dispute messages"
on public.dispute_messages
for insert
to authenticated
with check (
    sender_id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = dispute_messages.dispute_id
          and dispute.status in ('open', 'investigating', 'under_review', 'awaiting_response')
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

create or replace function public.get_my_disputes()
returns table (
    id uuid,
    order_id uuid,
    reason text,
    details text,
    status text,
    resolution text,
    created_at timestamptz,
    updated_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if (select auth.uid()) is null then
        raise exception 'Authentication required.';
    end if;
    if not public.is_current_user_active() then
        raise exception 'Your account is currently restricted.';
    end if;

    return query
    select
        dispute.id,
        dispute.order_id,
        dispute.reason,
        dispute.details,
        dispute.status,
        dispute.resolution,
        dispute.created_at,
        dispute.updated_at
    from public.order_disputes as dispute
    join public.service_orders as service_order
      on service_order.id = dispute.order_id
    where dispute.reporter_id = (select auth.uid())
       or service_order.buyer_id = (select auth.uid())
       or service_order.seller_id = (select auth.uid())
    order by dispute.created_at desc;
end;
$$;

alter function public.get_my_disputes() owner to postgres;
revoke all on function public.get_my_disputes() from public, anon;
grant execute on function public.get_my_disputes() to authenticated;

create or replace function public.get_dispute_conversation(p_dispute_id uuid)
returns setof public.dispute_messages
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_active() then
        raise exception 'Your account is currently restricted.';
    end if;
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
    from public.dispute_messages
    where dispute_id = p_dispute_id
    order by created_at;
end;
$$;

alter function public.get_dispute_conversation(uuid) owner to postgres;
revoke all on function public.get_dispute_conversation(uuid) from public, anon;
grant execute on function public.get_dispute_conversation(uuid) to authenticated;

create or replace function public.admin_get_studentplug_disputes(p_limit integer default 500)
returns table (
    id uuid,
    order_id uuid,
    opened_by uuid,
    subject text,
    reason text,
    description text,
    status text,
    resolution text,
    resolution_type text,
    resolution_note text,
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
        dispute.id,
        dispute.order_id,
        dispute.reporter_id,
        dispute.reason,
        dispute.reason,
        coalesce(dispute.details, 'No additional details provided.') ,
        dispute.status,
        dispute.resolution,
        dispute.resolution_type,
        dispute.resolution_note,
        dispute.created_at,
        dispute.updated_at
    from public.order_disputes as dispute
    order by
        case dispute.status
            when 'open' then 1
            when 'under_review' then 2
            when 'investigating' then 3
            when 'awaiting_response' then 4
            else 5
        end,
        dispute.created_at desc
    limit least(greatest(coalesce(p_limit, 500), 1), 500);
end;
$$;

alter function public.admin_get_studentplug_disputes(integer) owner to postgres;
revoke all on function public.admin_get_studentplug_disputes(integer) from public, anon;
grant execute on function public.admin_get_studentplug_disputes(integer) to authenticated;

create or replace function public.admin_get_studentplug_dispute_messages(p_dispute_id uuid)
returns setof public.dispute_messages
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
    from public.dispute_messages
    where dispute_id = p_dispute_id
    order by created_at;
end;
$$;

alter function public.admin_get_studentplug_dispute_messages(uuid) owner to postgres;
revoke all on function public.admin_get_studentplug_dispute_messages(uuid) from public, anon;
grant execute on function public.admin_get_studentplug_dispute_messages(uuid) to authenticated;

create or replace function public.send_studentplug_dispute_message(
    p_dispute_id uuid,
    p_message text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    return public.send_dispute_message(p_dispute_id, p_message, array[]::text[]);
end;
$$;

alter function public.send_studentplug_dispute_message(uuid, text) owner to postgres;
revoke all on function public.send_studentplug_dispute_message(uuid, text) from public, anon;
grant execute on function public.send_studentplug_dispute_message(uuid, text) to authenticated;

create or replace function public.admin_resolve_studentplug_dispute(
    p_dispute_id uuid,
    p_status text,
    p_resolution text,
    p_resolution_note text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    related_order_id uuid;
    normalized_status text;
    normalized_note text := nullif(btrim(p_resolution_note), '');
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    normalized_status := p_status;
    if normalized_status not in (
        'open',
        'under_review',
        'awaiting_response',
        'investigating',
        'resolved',
        'rejected'
    ) then
        raise exception 'Invalid dispute status.';
    end if;

    if p_resolution is not null
       and p_resolution not in (
           'buyer_favoured',
           'seller_favoured',
           'mutual_agreement',
           'no_action'
       ) then
        raise exception 'Invalid resolution type.';
    end if;

    if normalized_note is not null and length(normalized_note) > 3000 then
        raise exception 'Resolution note must be 3000 characters or fewer.';
    end if;

    update public.order_disputes
    set
        status = normalized_status,
        resolution = normalized_note,
        resolution_type = p_resolution,
        resolution_note = normalized_note,
        reviewed_by = (select auth.uid()),
        reviewed_at = now(),
        updated_at = now()
    where id = p_dispute_id
    returning order_id into related_order_id;

    if not found then
        raise exception 'Dispute was not found.';
    end if;

    if normalized_status in ('resolved', 'rejected') then
        update public.service_order_payments
        set status = 'held'
        where order_id = related_order_id
          and status = 'disputed';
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
        'dispute_updated',
        'dispute',
        p_dispute_id,
        jsonb_build_object(
            'status', normalized_status,
            'resolution_type', p_resolution,
            'resolution_note', normalized_note
        )
    );

    return true;
end;
$$;

alter function public.admin_resolve_studentplug_dispute(uuid, text, text, text) owner to postgres;
revoke all on function public.admin_resolve_studentplug_dispute(uuid, text, text, text) from public, anon;
grant execute on function public.admin_resolve_studentplug_dispute(uuid, text, text, text) to authenticated;

create or replace function public.send_dispute_message(
    p_dispute_id uuid,
    p_message text,
    p_evidence_paths text[] default array[]::text[]
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    new_message_id uuid;
    normalized_message text := btrim(p_message);
    can_access boolean;
    stored_file_count integer;
    admin_sender boolean := coalesce((select public.is_current_user_admin()), false);
begin
    if length(normalized_message) not between 1 and 5000 then
        raise exception 'Message must be between 1 and 5000 characters.';
    end if;
    if cardinality(coalesce(p_evidence_paths, array[]::text[])) > 10 then
        raise exception 'A message can include at most 10 evidence files.';
    end if;
    if not public.is_current_user_active() then
        raise exception 'Your account is currently restricted.';
    end if;

    select exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id = p_dispute_id
          and dispute.status in ('open', 'investigating', 'under_review', 'awaiting_response')
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or admin_sender
          )
    ) into can_access;

    if not can_access then
        raise exception 'Dispute not found, closed, or access denied.';
    end if;

    select count(*)
    into stored_file_count
    from unnest(coalesce(p_evidence_paths, array[]::text[])) as requested(path)
    join storage.objects as object
      on object.bucket_id = 'dispute-evidence'
     and object.name = requested.path
    where (storage.foldername(object.name))[1] = p_dispute_id::text
      and (
          admin_sender
          or (storage.foldername(object.name))[2] = (select auth.uid())::text
      );

    if stored_file_count <> cardinality(coalesce(p_evidence_paths, array[]::text[])) then
        raise exception 'One or more evidence files are invalid or inaccessible.';
    end if;

    insert into public.dispute_messages (
        dispute_id,
        sender_id,
        message,
        is_admin,
        evidence_paths
    )
    values (
        p_dispute_id,
        (select auth.uid()),
        normalized_message,
        admin_sender,
        coalesce(p_evidence_paths, array[]::text[])
    )
    returning id into new_message_id;

    return new_message_id;
end;
$$;

alter function public.send_dispute_message(uuid, text, text[]) owner to postgres;
revoke all on function public.send_dispute_message(uuid, text, text[]) from public, anon;
grant execute on function public.send_dispute_message(uuid, text, text[]) to authenticated;

insert into storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
values (
    'dispute-evidence',
    'dispute-evidence',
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

drop policy if exists "Dispute parties can upload their evidence"
    on storage.objects;
create policy "Dispute parties can upload their evidence"
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'dispute-evidence'
    and public.is_current_user_active()
    and (storage.foldername(name))[1] <> ''
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id::text = (storage.foldername(name))[1]
          and dispute.status in ('open', 'investigating', 'under_review', 'awaiting_response')
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

drop policy if exists "Dispute parties and admins can view evidence"
    on storage.objects;
create policy "Dispute parties and admins can view evidence"
on storage.objects
for select
to authenticated
using (
    bucket_id = 'dispute-evidence'
    and public.is_current_user_active()
    and exists (
        select 1
        from public.order_disputes as dispute
        join public.service_orders as service_order
          on service_order.id = dispute.order_id
        where dispute.id::text = (storage.foldername(name))[1]
          and (
              dispute.reporter_id = (select auth.uid())
              or service_order.buyer_id = (select auth.uid())
              or service_order.seller_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

drop policy if exists "Evidence owners can remove their evidence"
    on storage.objects;
create policy "Evidence owners can remove their evidence"
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'dispute-evidence'
    and public.is_current_user_active()
    and (storage.foldername(name))[2] = (select auth.uid())::text
);

commit;
