begin;

create or replace function public.get_studentplug_conversation_profile_photo(
    p_user_id uuid
)
returns table (
    id uuid,
    full_name text,
    role text,
    profile_image_url text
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
        profile.profile_image_url
    from public.profiles as profile
    where profile.id = p_user_id
      and profile.role in ('student', 'employer');
end;
$$;

alter function public.get_studentplug_conversation_profile_photo(uuid) owner to postgres;
revoke all on function public.get_studentplug_conversation_profile_photo(uuid)
    from public, anon;
grant execute on function public.get_studentplug_conversation_profile_photo(uuid)
    to authenticated;

commit;
