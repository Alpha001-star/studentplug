-- Per-user chat hiding and restricted recipient search for messaging.

begin;

do $$
begin
    if to_regclass('public.conversations') is null
        or to_regclass('public.conversation_participants') is null
        or to_regclass('public.profiles') is null
        or to_regclass('public.account_restrictions') is null
        or to_regprocedure('public.is_current_user_active()') is null
        or to_regprocedure('public.is_studentplug_conversation_member(uuid)') is null
    then
        raise exception 'Apply messaging.sql and admin-management.sql before messaging-chat-management.sql.';
    end if;
end;
$$;

create table if not exists public.conversation_hidden_for_user (
    conversation_id uuid not null
        references public.conversations(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    hidden_at timestamptz not null default now(),
    primary key (conversation_id, user_id)
);

create index if not exists conversation_hidden_for_user_user_idx
    on public.conversation_hidden_for_user (user_id, conversation_id);

alter table public.conversation_hidden_for_user enable row level security;
revoke all on public.conversation_hidden_for_user from public, anon, authenticated;

create or replace function public.get_hidden_studentplug_conversations()
returns table (conversation_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
    select hidden.conversation_id
    from public.conversation_hidden_for_user as hidden
    where hidden.user_id = (select auth.uid())
      and public.is_current_user_active();
$$;

alter function public.get_hidden_studentplug_conversations() owner to postgres;
revoke all on function public.get_hidden_studentplug_conversations()
    from public, anon;
grant execute on function public.get_hidden_studentplug_conversations()
    to authenticated;

create or replace function public.set_studentplug_conversation_hidden(
    p_conversation_id uuid,
    p_hidden boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'Sign in with an active account to manage conversations.';
    end if;

    if p_conversation_id is null
        or not public.is_studentplug_conversation_member(p_conversation_id)
    then
        raise exception 'You can only manage your own conversations.';
    end if;

    if coalesce(p_hidden, false) then
        insert into public.conversation_hidden_for_user (
            conversation_id,
            user_id
        )
        values (p_conversation_id, current_user_id)
        on conflict (conversation_id, user_id) do nothing;
    else
        delete from public.conversation_hidden_for_user
        where conversation_id = p_conversation_id
          and user_id = current_user_id;
    end if;
end;
$$;

alter function public.set_studentplug_conversation_hidden(uuid, boolean)
    owner to postgres;
revoke all on function public.set_studentplug_conversation_hidden(uuid, boolean)
    from public, anon;
grant execute on function public.set_studentplug_conversation_hidden(uuid, boolean)
    to authenticated;

create or replace function public.search_studentplug_message_recipients(
    p_query text
)
returns table (id uuid, full_name text, role text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    search_term text := btrim(coalesce(p_query, ''));
begin
    if current_user_id is null or not public.is_current_user_active() then
        raise exception 'Sign in with an active account to search members.';
    end if;

    if length(search_term) < 2 then
        return;
    end if;

    return query
    select profile.id, profile.full_name, profile.role
    from public.profiles as profile
    where profile.id <> current_user_id
      and profile.role in ('student', 'employer')
      and nullif(btrim(profile.full_name), '') is not null
      and position(lower(search_term) in lower(profile.full_name)) > 0
      and not exists (
          select 1
          from public.account_restrictions as restriction
          where restriction.user_id = profile.id
            and restriction.is_active
            and (
                restriction.suspended_until is null
                or restriction.suspended_until > now()
            )
      )
    order by profile.full_name
    limit 20;
end;
$$;

alter function public.search_studentplug_message_recipients(text)
    owner to postgres;
revoke all on function public.search_studentplug_message_recipients(text)
    from public, anon;
grant execute on function public.search_studentplug_message_recipients(text)
    to authenticated;

commit;
