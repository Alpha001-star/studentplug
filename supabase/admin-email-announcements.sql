begin;

create or replace function public.admin_send_studentplug_announcement(
    p_title text,
    p_message text,
    p_target text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    normalized_title text := btrim(p_title);
    normalized_message text := btrim(p_message);
    inserted_count integer := 0;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    if length(normalized_title) not between 1 and 998 then
        raise exception 'Announcement title must be between 1 and 998 characters.';
    end if;
    if length(normalized_message) not between 1 and 5000 then
        raise exception 'Announcement message must be between 1 and 5000 characters.';
    end if;
    if p_target not in ('all', 'student', 'employer') then
        raise exception 'Invalid announcement audience.';
    end if;

    insert into public.email_notifications (
        user_id,
        recipient_email,
        recipient_name,
        event_type,
        subject,
        html_content,
        text_content,
        idempotency_key
    )
    select
        profile.id,
        profile.email,
        profile.full_name,
        'admin_announcement',
        normalized_title,
        '<p>' || replace(normalized_message, E'\n', '<br>') || '</p>',
        normalized_message,
        'announcement-' || gen_random_uuid()::text
    from public.profiles as profile
    where nullif(btrim(profile.email), '') is not null
      and (
          p_target = 'all'
          or (p_target = 'student' and profile.role = 'student')
          or (p_target = 'employer' and profile.role = 'employer')
      );

    get diagnostics inserted_count = row_count;
    return inserted_count;
end;
$$;

alter function public.admin_send_studentplug_announcement(text, text, text) owner to postgres;
revoke all on function public.admin_send_studentplug_announcement(text, text, text) from public, anon;
grant execute on function public.admin_send_studentplug_announcement(text, text, text) to authenticated;

commit;
