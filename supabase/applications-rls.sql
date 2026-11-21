-- Run this in the Supabase SQL Editor to replace recursive applications policies.
-- Employers can access applications only for jobs they own; students can access
-- only their own applications.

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
    );
$$;

create or replace function public.is_application_job_owner(target_job_id uuid)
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
          and employer_id = (select auth.uid())
    );
$$;

revoke all on function public.application_job_exists(uuid) from public;
revoke all on function public.is_application_job_owner(uuid) from public;

grant execute on function public.application_job_exists(uuid) to authenticated;
grant execute on function public.is_application_job_owner(uuid) to authenticated;

do $$
declare
    existing_policy record;
begin
    for existing_policy in
        select policyname
        from pg_policies
        where schemaname = 'public'
          and tablename = 'applications'
    loop
        execute format(
            'drop policy %I on public.applications',
            existing_policy.policyname
        );
    end loop;
end;
$$;

alter table public.applications enable row level security;

create policy "Students can view their own applications"
on public.applications
for select
to authenticated
using (student_id = (select auth.uid()));

create policy "Employers can view applications for their jobs"
on public.applications
for select
to authenticated
using (public.is_application_job_owner(job_id));

create policy "Students can submit their own applications"
on public.applications
for insert
to authenticated
with check (
    student_id = (select auth.uid())
    and public.application_job_exists(job_id)
);

create policy "Employers can update applications for their jobs"
on public.applications
for update
to authenticated
using (public.is_application_job_owner(job_id))
with check (public.is_application_job_owner(job_id));
