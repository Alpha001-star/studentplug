-- Private one-to-one messaging for active StudentPlug members.

begin;

do $$
begin
    if to_regclass('public.account_restrictions') is null
        or to_regprocedure('public.is_current_user_active()') is null
    then
        raise exception 'Apply admin-management.sql before messaging.sql.';
    end if;
end;
$$;

create table if not exists public.conversations (
    id uuid primary key default gen_random_uuid(),
    participant_low_id uuid not null references auth.users(id) on delete cascade,
    participant_high_id uuid not null references auth.users(id) on delete cascade,
    created_at timestamptz not null default now(),
    constraint conversations_distinct_participants
        check (participant_low_id < participant_high_id),
    constraint conversations_one_pair
        unique (participant_low_id, participant_high_id)
);

create table if not exists public.conversation_participants (
    conversation_id uuid not null references public.conversations(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    last_read_at timestamptz not null default now(),
    primary key (conversation_id, user_id)
);

create index if not exists conversation_participants_user_idx
    on public.conversation_participants (user_id, conversation_id);

create table if not exists public.messages (
    id uuid primary key default gen_random_uuid(),
    conversation_id uuid not null references public.conversations(id) on delete cascade,
    sender_id uuid not null references auth.users(id) on delete restrict,
    message text not null
        check (length(btrim(message)) between 1 and 5000),
    created_at timestamptz not null default now()
);

create index if not exists messages_conversation_created_idx
    on public.messages (conversation_id, created_at);

alter table public.conversations enable row level security;
alter table public.conversation_participants enable row level security;
alter table public.messages enable row level security;

revoke all on public.conversations from public, anon, authenticated;
revoke all on public.conversation_participants from public, anon, authenticated;
revoke all on public.messages from public, anon, authenticated;
grant select, update (last_read_at)
    on public.conversation_participants to authenticated;
grant select, insert on public.messages to authenticated;

create or replace function public.is_studentplug_conversation_member(
    target_conversation_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.conversation_participants as participant
        where participant.conversation_id = target_conversation_id
          and participant.user_id = (select auth.uid())
    );
$$;

alter function public.is_studentplug_conversation_member(uuid) owner to postgres;
revoke all on function public.is_studentplug_conversation_member(uuid)
    from public, anon;
grant execute on function public.is_studentplug_conversation_member(uuid)
    to authenticated;

drop policy if exists "Active members can view conversation participants"
    on public.conversation_participants;
create policy "Active members can view conversation participants"
on public.conversation_participants
for select
to authenticated
using (
    public.is_current_user_active()
    and (select public.is_studentplug_conversation_member(conversation_id))
);

drop policy if exists "Members can update their own read position"
    on public.conversation_participants;
create policy "Members can update their own read position"
on public.conversation_participants
for update
to authenticated
using (
    user_id = (select auth.uid())
    and public.is_current_user_active()
    and (select public.is_studentplug_conversation_member(conversation_id))
)
with check (
    user_id = (select auth.uid())
    and public.is_current_user_active()
    and (select public.is_studentplug_conversation_member(conversation_id))
);

drop policy if exists "Active members can view conversation messages"
    on public.messages;
create policy "Active members can view conversation messages"
on public.messages
for select
to authenticated
using (
    public.is_current_user_active()
    and (select public.is_studentplug_conversation_member(conversation_id))
);

drop policy if exists "Active members can send conversation messages"
    on public.messages;
create policy "Active members can send conversation messages"
on public.messages
for insert
to authenticated
with check (
    sender_id = (select auth.uid())
    and public.is_current_user_active()
    and (select public.is_studentplug_conversation_member(conversation_id))
);

create or replace function public.create_studentplug_conversation(
    p_other_user uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    current_user_role text;
    other_user_role text;
    participant_low uuid;
    participant_high uuid;
    conversation_uuid uuid;
begin
    if current_user_id is null then
        raise exception 'Sign in before starting a conversation.';
    end if;

    if not public.is_current_user_active() then
        raise exception 'This account is suspended.';
    end if;

    if p_other_user is null or p_other_user = current_user_id then
        raise exception 'Choose another StudentPlug member to message.';
    end if;

    select profile.role into current_user_role
    from public.profiles as profile
    where profile.id = current_user_id;

    select profile.role into other_user_role
    from public.profiles as profile
    where profile.id = p_other_user;

    if current_user_role is null
        or current_user_role not in ('student', 'employer')
        or other_user_role is null
        or other_user_role not in ('student', 'employer')
    then
        raise exception 'Messaging is available only between student and employer accounts.';
    end if;

    if exists (
        select 1
        from public.account_restrictions as restriction
        where restriction.user_id = p_other_user
          and restriction.is_active
          and (
              restriction.suspended_until is null
              or restriction.suspended_until > now()
          )
    ) then
        raise exception 'This member is currently unavailable.';
    end if;

    participant_low := least(current_user_id, p_other_user);
    participant_high := greatest(current_user_id, p_other_user);

    insert into public.conversations (
        participant_low_id,
        participant_high_id
    )
    values (participant_low, participant_high)
    on conflict (participant_low_id, participant_high_id) do nothing
    returning id into conversation_uuid;

    if conversation_uuid is null then
        select conversation.id into conversation_uuid
        from public.conversations as conversation
        where conversation.participant_low_id = participant_low
          and conversation.participant_high_id = participant_high;
    end if;

    insert into public.conversation_participants (
        conversation_id,
        user_id
    )
    values
        (conversation_uuid, participant_low),
        (conversation_uuid, participant_high)
    on conflict (conversation_id, user_id) do nothing;

    return conversation_uuid;
end;
$$;

alter function public.create_studentplug_conversation(uuid) owner to postgres;
revoke all on function public.create_studentplug_conversation(uuid)
    from public, anon;
grant execute on function public.create_studentplug_conversation(uuid)
    to authenticated;

create or replace function public.get_studentplug_conversation_profile(
    p_user_id uuid
)
returns table (id uuid, full_name text, role text)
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
    select profile.id, profile.full_name, profile.role
    from public.profiles as profile
    where profile.id = p_user_id
      and profile.role in ('student', 'employer');
end;
$$;

alter function public.get_studentplug_conversation_profile(uuid) owner to postgres;
revoke all on function public.get_studentplug_conversation_profile(uuid)
    from public, anon;
grant execute on function public.get_studentplug_conversation_profile(uuid)
    to authenticated;

do $$
begin
    if not exists (
        select 1 from pg_publication where pubname = 'supabase_realtime'
    ) then
        raise exception 'The supabase_realtime publication is unavailable.';
    end if;

    if not exists (
        select 1
        from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = 'messages'
    ) then
        execute 'alter publication supabase_realtime add table public.messages';
    end if;

    if not exists (
        select 1
        from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = 'conversation_participants'
    ) then
        execute 'alter publication supabase_realtime add table public.conversation_participants';
    end if;
end;
$$;

commit;
