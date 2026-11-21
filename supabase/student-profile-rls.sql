-- Allow employers to view profiles only for students who applied to their jobs.
-- SECURITY DEFINER avoids re-entering applications/jobs RLS policies from profiles.

create or replace function public.employer_can_view_applicant_profile(target_student_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.applications as application
        join public.jobs as job on job.id = application.job_id
        where application.student_id = target_student_id
          and job.employer_id = (select auth.uid())
    );
$$;

alter function public.employer_can_view_applicant_profile(uuid) owner to postgres;
revoke all on function public.employer_can_view_applicant_profile(uuid) from public;
grant execute on function public.employer_can_view_applicant_profile(uuid) to authenticated;

drop policy if exists "Employers can view profiles of applicants"
on public.profiles;

create policy "Employers can view profiles of applicants"
on public.profiles
for select
to authenticated
using (public.employer_can_view_applicant_profile(id));
