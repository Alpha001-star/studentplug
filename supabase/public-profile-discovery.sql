begin;

create or replace function public.get_studentplug_public_profiles()
returns table (
    id uuid,
    full_name text,
    role text,
    profile_image_url text,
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
    github_url text,
    company_name text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    viewer_role text;
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'Sign in with an active account to discover public profiles.';
    end if;

    select profile.role
    into viewer_role
    from public.profiles as profile
    where profile.id = current_user_id;

    if viewer_role is distinct from 'employer' then
        raise exception 'Only employer accounts can search public student profiles.';
    end if;

    return query
    select
        target.id,
        target.full_name,
        target.role,
        target.profile_image_url,
        student.headline,
        student.bio,
        coalesce(student.skills, array[]::text[]),
        student.university,
        student.department,
        student.education_level,
        student.location,
        student.availability,
        student.portfolio_url,
        student.linkedin_url,
        student.github_url,
        target.company_name
    from public.profiles as target
    left join public.student_profiles as student
      on student.id = target.id
    where target.id <> current_user_id
      and target.role = 'student'
      and student.is_public
    order by target.full_name, target.id;
end;
$$;

alter function public.get_studentplug_public_profiles() owner to postgres;
revoke all on function public.get_studentplug_public_profiles() from public, anon;
grant execute on function public.get_studentplug_public_profiles() to authenticated;

commit;
