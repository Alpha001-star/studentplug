begin;

create or replace function public.get_studentplug_conversation_profile_card(
    p_user_id uuid
)
returns table (
    id uuid,
    full_name text,
    role text,
    profile_image_url text,
    profile_details_public boolean,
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
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'Sign in with an active account to view conversation details.';
    end if;

    if p_user_id is null or p_user_id = current_user_id
        or not exists (
            select 1
            from public.conversation_participants as current_participant
            join public.conversation_participants as other_participant
              on other_participant.conversation_id = current_participant.conversation_id
            where current_participant.user_id = current_user_id
              and other_participant.user_id = p_user_id
        )
    then
        raise exception 'You can only view profiles of your conversation participants.';
    end if;

    return query
    select
        profile.id,
        profile.full_name,
        profile.role,
        profile.profile_image_url,
        profile.role = 'employer' or coalesce(student.is_public, false),
        case
            when profile.role = 'employer' then profile.company_name
            when student.is_public then student.headline
            else null
        end,
        case when student.is_public then student.bio else null end,
        case
            when profile.role = 'student' and student.is_public
                then coalesce(student.skills, array[]::text[])
            else array[]::text[]
        end,
        case when student.is_public then student.university else null end,
        case when student.is_public then student.department else null end,
        case when student.is_public then student.education_level else null end,
        case when student.is_public then student.location else null end,
        case when student.is_public then student.availability else null end,
        case when student.is_public then student.portfolio_url else null end,
        case when student.is_public then student.linkedin_url else null end,
        case when student.is_public then student.github_url else null end,
        profile.company_name
    from public.profiles as profile
    left join public.student_profiles as student
      on student.id = profile.id
    where profile.id = p_user_id
      and profile.role in ('student', 'employer');
end;
$$;

alter function public.get_studentplug_conversation_profile_card(uuid) owner to postgres;
revoke all on function public.get_studentplug_conversation_profile_card(uuid)
    from public, anon;
grant execute on function public.get_studentplug_conversation_profile_card(uuid)
    to authenticated;

commit;
