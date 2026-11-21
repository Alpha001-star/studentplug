begin;

create table if not exists public.saved_jobs (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    job_id uuid not null references public.jobs(id) on delete cascade,
    created_at timestamptz not null default now(),
    constraint saved_jobs_unique_user_job unique (user_id, job_id)
);

create index if not exists saved_jobs_user_created_idx
    on public.saved_jobs (user_id, created_at desc);

alter table public.saved_jobs enable row level security;

revoke all on public.saved_jobs from public, anon, authenticated;
grant select, insert, delete on public.saved_jobs to authenticated;

drop policy if exists "Users can view their saved jobs"
    on public.saved_jobs;
create policy "Users can view their saved jobs"
on public.saved_jobs
for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists "Users can save active jobs"
    on public.saved_jobs;
create policy "Users can save active jobs"
on public.saved_jobs
for insert
to authenticated
with check (
    user_id = (select auth.uid())
    and exists (
        select 1
        from public.jobs as job
        where job.id = saved_jobs.job_id
          and job.status = 'active'
          and job.employer_id <> (select auth.uid())
    )
);

drop policy if exists "Users can remove their saved jobs"
    on public.saved_jobs;
create policy "Users can remove their saved jobs"
on public.saved_jobs
for delete
to authenticated
using (user_id = (select auth.uid()));

commit;
