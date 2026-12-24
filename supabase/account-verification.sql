-- Private account-verification documents and administrator review workflow.

create table if not exists public.verified_accounts (
    user_id uuid primary key references auth.users(id) on delete cascade,
    verified_at timestamptz not null default now(),
    verified_by uuid not null references auth.users(id) on delete restrict
);

create table if not exists public.verification_requests (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    account_type text not null
        check (account_type in ('student', 'employer')),
    document_type text not null
        check (document_type in (
            'student_id',
            'school_letter',
            'government_id',
            'business_registration'
        )),
    document_path text not null,
    status text not null default 'pending'
        check (status in ('pending', 'approved', 'rejected')),
    admin_note text,
    submitted_at timestamptz not null default now(),
    reviewed_at timestamptz,
    reviewed_by uuid references auth.users(id) on delete set null,
    constraint verification_requests_document_path_user
        check (document_path like user_id::text || '/%'),
    constraint verification_requests_admin_note_length
        check (admin_note is null or length(admin_note) <= 1000),
    constraint verification_requests_review_fields
        check (
            (status = 'pending' and reviewed_at is null and reviewed_by is null)
            or
            (status <> 'pending' and reviewed_at is not null and reviewed_by is not null)
        )
);

create unique index if not exists verification_requests_one_pending_per_user
    on public.verification_requests (user_id)
    where status = 'pending';

create index if not exists verification_requests_submitted_at_idx
    on public.verification_requests (submitted_at desc);

alter table public.verified_accounts enable row level security;
alter table public.verification_requests enable row level security;

revoke all on public.verified_accounts from public, anon, authenticated;
grant select (user_id, verified_at) on public.verified_accounts to authenticated;

drop policy if exists "Authenticated users can view verification badges"
    on public.verified_accounts;
create policy "Authenticated users can view verification badges"
    on public.verified_accounts
    for select
    to authenticated
    using (public.is_current_user_active());

revoke all on public.verification_requests from public, anon, authenticated;
grant select (
    id,
    user_id,
    account_type,
    document_type,
    document_path,
    status,
    admin_note,
    submitted_at,
    reviewed_at
) on public.verification_requests to authenticated;
grant insert (user_id, account_type, document_type, document_path)
    on public.verification_requests to authenticated;
grant select on public.verification_requests to service_role;
revoke update on public.verification_requests
    from public, anon, authenticated, service_role;

-- Remove any earlier direct-write policies; reviews must go through the admin RPC.
do $$
declare
    update_policy record;
begin
    for update_policy in
        select policyname
        from pg_catalog.pg_policies
        where schemaname = 'public'
          and tablename = 'verification_requests'
          and cmd in ('UPDATE', 'ALL')
    loop
        execute format(
            'drop policy if exists %I on public.verification_requests',
            update_policy.policyname
        );
    end loop;
end;
$$;

drop policy if exists "Users can view their verification requests"
    on public.verification_requests;
create policy "Users can view their verification requests"
    on public.verification_requests
    for select
    to authenticated
    using (
        user_id = (select auth.uid())
        and public.is_current_user_active()
    );

drop policy if exists "Admins can view verification requests"
    on public.verification_requests;
create policy "Admins can view verification requests"
    on public.verification_requests
    for select
    to authenticated
    using (public.is_current_user_admin());

drop policy if exists "Users can submit verification requests"
    on public.verification_requests;
create policy "Users can submit verification requests"
    on public.verification_requests
    for insert
    to authenticated
    with check (
        user_id = (select auth.uid())
        and status = 'pending'
        and admin_note is null
        and reviewed_at is null
        and reviewed_by is null
        and public.is_current_user_active()
        and exists (
            select 1
            from public.profiles as applicant
            where applicant.id = (select auth.uid())
              and applicant.role = account_type
              and applicant.role in ('student', 'employer')
        )
        and not exists (
            select 1
            from public.verified_accounts as verified
            where verified.user_id = (select auth.uid())
        )
        and not exists (
            select 1
            from public.verification_requests as pending_request
            where pending_request.user_id = (select auth.uid())
              and pending_request.status = 'pending'
        )
        and exists (
            select 1
            from storage.objects as document
            where document.bucket_id = 'verification-documents'
              and document.name = document_path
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
    'verification-documents',
    'verification-documents',
    false,
    5242880,
    array['application/pdf', 'image/jpeg', 'image/png']
)
on conflict (id) do update
set
    public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Applicants can upload verification documents"
    on storage.objects;

create or replace function public.user_has_unsubmitted_verification_document()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from storage.objects as prior_document
        where prior_document.bucket_id = 'verification-documents'
          and (storage.foldername(prior_document.name))[1]
                = (select auth.uid())::text
          and not exists (
              select 1
              from public.verification_requests as submitted_request
              where submitted_request.document_path = prior_document.name
          )
    );
$$;

alter function public.user_has_unsubmitted_verification_document()
    owner to postgres;
revoke all on function public.user_has_unsubmitted_verification_document()
    from public, anon;
grant execute on function public.user_has_unsubmitted_verification_document()
    to authenticated;

create policy "Applicants can upload verification documents"
    on storage.objects
    for insert
    to authenticated
    with check (
        bucket_id = 'verification-documents'
        and (storage.foldername(name))[1] = (select auth.uid())::text
        and public.is_current_user_active()
        and exists (
            select 1
            from public.profiles as applicant
            where applicant.id = (select auth.uid())
              and applicant.role in ('student', 'employer')
        )
        and not exists (
            select 1
            from public.verified_accounts as verified
            where verified.user_id = (select auth.uid())
        )
        and not exists (
            select 1
            from public.verification_requests as pending_request
            where pending_request.user_id = (select auth.uid())
              and pending_request.status = 'pending'
        )
        and not public.user_has_unsubmitted_verification_document()
    );

drop policy if exists "Applicants and admins can view verification documents"
    on storage.objects;
create policy "Applicants and admins can view verification documents"
    on storage.objects
    for select
    to authenticated
    using (
        bucket_id = 'verification-documents'
        and (
            (storage.foldername(name))[1] = (select auth.uid())::text
            or public.is_current_user_admin()
        )
    );

drop policy if exists "Applicants can remove unsubmitted verification documents"
    on storage.objects;
create policy "Applicants can remove unsubmitted verification documents"
    on storage.objects
    for delete
    to authenticated
    using (
        bucket_id = 'verification-documents'
        and (storage.foldername(name))[1] = (select auth.uid())::text
        and not exists (
            select 1
            from public.verification_requests as request
            where request.document_path = name
        )
    );

create or replace function public.admin_review_verification_request(
    p_request_id uuid,
    p_decision text,
    p_admin_note text,
    p_admin_id uuid
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    request_row public.verification_requests%rowtype;
    normalized_note text := nullif(btrim(p_admin_note), '');
begin
    if p_decision is null or p_decision not in ('approved', 'rejected') then
        raise exception 'Choose an approval or rejection decision.';
    end if;

    if length(coalesce(normalized_note, '')) > 1000 then
        raise exception 'The review note must be 1000 characters or fewer.';
    end if;

    if p_decision = 'rejected' and length(coalesce(normalized_note, '')) < 3 then
        raise exception 'Enter a rejection reason of at least three characters.';
    end if;

    if not exists (
        select 1
        from public.profiles as administrator
        where administrator.id = p_admin_id
          and administrator.role = 'admin'
    ) then
        raise exception 'Administrator access required.';
    end if;

    select *
    into request_row
    from public.verification_requests
    where id = p_request_id
    for update;

    if not found then
        raise exception 'Verification request not found.';
    end if;

    if request_row.status <> 'pending' then
        raise exception 'This verification request has already been reviewed.';
    end if;

    if p_decision = 'approved' then
        insert into public.verified_accounts (user_id, verified_by)
        values (request_row.user_id, p_admin_id)
        on conflict (user_id) do nothing;

        if not found then
            raise exception 'This account is already verified.';
        end if;
    end if;

    update public.verification_requests
    set
        status = p_decision,
        admin_note = normalized_note,
        reviewed_at = now(),
        reviewed_by = p_admin_id
    where id = p_request_id;

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        p_admin_id,
        'verification_' || p_decision,
        'verification_request',
        p_request_id,
        jsonb_build_object(
            'user_id', request_row.user_id,
            'account_type', request_row.account_type,
            'admin_note', normalized_note
        )
    );

    return p_decision;
end;
$$;

revoke all on function public.admin_review_verification_request(uuid, text, text, uuid)
    from public, anon, authenticated;
grant execute on function public.admin_review_verification_request(uuid, text, text, uuid)
    to service_role;
