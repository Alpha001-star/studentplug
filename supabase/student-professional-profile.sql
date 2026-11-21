-- Student professional profiles and portfolio projects.

begin;

do $$
begin
    if to_regclass('public.profiles') is null
        or to_regprocedure('public.is_current_user_active()') is null
    then
        raise exception 'Apply admin-management.sql before student-professional-profile.sql.';
    end if;
end;
$$;

create table if not exists public.student_profiles (
    id uuid primary key references public.profiles(id) on delete cascade,
    headline text check (char_length(headline) <= 120),
    bio text check (char_length(bio) <= 1500),
    skills text[] not null default array[]::text[]
        check (cardinality(skills) <= 30),
    university text,
    department text,
    education_level text,
    location text,
    availability text not null default 'Available'
        check (availability in ('Available', 'Part-time', 'Not Available')),
    portfolio_url text check (portfolio_url is null or portfolio_url ~* '^https?://'),
    linkedin_url text check (linkedin_url is null or linkedin_url ~* '^https?://'),
    github_url text check (github_url is null or github_url ~* '^https?://'),
    is_public boolean not null default true,
    updated_at timestamptz not null default now()
);

create table if not exists public.student_projects (
    id uuid primary key default gen_random_uuid(),
    student_id uuid not null references public.profiles(id) on delete cascade,
    title text not null check (char_length(btrim(title)) between 1 and 120),
    description text check (char_length(description) <= 1000),
    project_url text check (project_url is null or project_url ~* '^https?://'),
    created_at timestamptz not null default now()
);

create index if not exists student_projects_student_created_idx
    on public.student_projects (student_id, created_at desc);

alter table public.student_profiles enable row level security;
alter table public.student_projects enable row level security;

revoke all on public.student_profiles from public, anon, authenticated;
revoke all on public.student_projects from public, anon, authenticated;
grant select, insert, update on public.student_profiles to authenticated;
grant select, insert, delete on public.student_projects to authenticated;

drop policy if exists "Students and employers can view professional profiles"
    on public.student_profiles;
create policy "Students and employers can view professional profiles"
on public.student_profiles
for select
to authenticated
using (
    public.is_current_user_active()
    and (
        id = (select auth.uid())
        or (
            is_public
            and exists (
                select 1
                from public.profiles as viewer
                where viewer.id = (select auth.uid())
                  and viewer.role = 'employer'
            )
        )
    )
);

drop policy if exists "Students can create their professional profile"
    on public.student_profiles;
create policy "Students can create their professional profile"
on public.student_profiles
for insert
to authenticated
with check (
    id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.profiles as owner
        where owner.id = (select auth.uid())
          and owner.role = 'student'
    )
);

drop policy if exists "Students can update their professional profile"
    on public.student_profiles;
create policy "Students can update their professional profile"
on public.student_profiles
for update
to authenticated
using (
    id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.profiles as owner
        where owner.id = (select auth.uid())
          and owner.role = 'student'
    )
)
with check (
    id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.profiles as owner
        where owner.id = (select auth.uid())
          and owner.role = 'student'
    )
);

drop policy if exists "Students and employers can view portfolio projects"
    on public.student_projects;
create policy "Students and employers can view portfolio projects"
on public.student_projects
for select
to authenticated
using (
    public.is_current_user_active()
    and (
        student_id = (select auth.uid())
        or (
            exists (
                select 1
                from public.profiles as viewer
                where viewer.id = (select auth.uid())
                  and viewer.role = 'employer'
            )
            and exists (
                select 1
                from public.student_profiles as profile
                where profile.id = student_projects.student_id
                  and profile.is_public
            )
        )
    )
);

drop policy if exists "Students can add their own portfolio projects"
    on public.student_projects;
create policy "Students can add their own portfolio projects"
on public.student_projects
for insert
to authenticated
with check (
    student_id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.profiles as owner
        where owner.id = (select auth.uid())
          and owner.role = 'student'
    )
);

drop policy if exists "Students can delete their own portfolio projects"
    on public.student_projects;
create policy "Students can delete their own portfolio projects"
on public.student_projects
for delete
to authenticated
using (
    student_id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.profiles as owner
        where owner.id = (select auth.uid())
          and owner.role = 'student'
    )
);

create or replace function public.get_public_student_talent()
returns table (
    id uuid,
    full_name text,
    headline text,
    bio text,
    skills text[],
    university text,
    department text,
    education_level text,
    location text,
    availability text,
    portfolio_url text,
    linkedin_url text,
    github_url text
)
language sql
stable
security definer
set search_path = ''
as $$
    select
        student.id,
        student.full_name,
        professional.headline,
        professional.bio,
        professional.skills,
        professional.university,
        professional.department,
        professional.education_level,
        professional.location,
        professional.availability,
        professional.portfolio_url,
        professional.linkedin_url,
        professional.github_url
    from public.student_profiles as professional
    join public.profiles as student
      on student.id = professional.id
    where professional.is_public
      and student.role = 'student'
      and public.is_current_user_active()
      and exists (
          select 1
          from public.profiles as viewer
          where viewer.id = (select auth.uid())
            and viewer.role = 'employer'
      )
    order by professional.updated_at desc, student.id;
$$;

alter function public.get_public_student_talent() owner to postgres;
revoke all on function public.get_public_student_talent() from public, anon;
grant execute on function public.get_public_student_talent() to authenticated;

commit;
