begin;

do $$
begin
    if to_regprocedure('public.is_current_user_admin()') is null
       or to_regprocedure('public.is_current_user_active()') is null then
        raise exception 'Apply supabase/admin-dashboard-rls.sql and supabase/admin-management.sql before supabase/support-center.sql.';
    end if;
end;
$$;

create table if not exists public.support_tickets (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    subject text not null
        check (length(btrim(subject)) between 3 and 150),
    category text not null
        check (category in (
            'account',
            'payments',
            'jobs',
            'services',
            'withdrawals',
            'verification',
            'technical',
            'other'
        )),
    status text not null default 'open'
        check (status in ('open', 'in_progress', 'waiting_for_user', 'resolved', 'closed')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

alter table public.support_tickets
    drop constraint if exists support_tickets_status_check;
alter table public.support_tickets
    add constraint support_tickets_status_check
    check (status in ('open', 'in_progress', 'waiting_for_user', 'resolved', 'closed'));

create index if not exists support_tickets_user_created_idx
    on public.support_tickets (user_id, created_at desc);

create table if not exists public.support_messages (
    id uuid primary key default gen_random_uuid(),
    ticket_id uuid not null
        references public.support_tickets(id) on delete cascade,
    sender_id uuid not null references auth.users(id) on delete cascade,
    message text not null
        check (length(btrim(message)) between 1 and 5000),
    is_admin boolean not null default false,
    created_at timestamptz not null default now()
);

create index if not exists support_messages_ticket_created_idx
    on public.support_messages (ticket_id, created_at);

alter table public.support_tickets enable row level security;
alter table public.support_messages enable row level security;

revoke all on public.support_tickets from public, anon, authenticated;
grant select, insert on public.support_tickets to authenticated;
grant update (status, updated_at) on public.support_tickets to authenticated;

drop policy if exists "Ticket owners and admins can view support tickets"
    on public.support_tickets;
create policy "Ticket owners and admins can view support tickets"
on public.support_tickets
for select
to authenticated
using (
    user_id = (select auth.uid())
    or (select public.is_current_user_admin())
);

drop policy if exists "Active users can create support tickets"
    on public.support_tickets;
create policy "Active users can create support tickets"
on public.support_tickets
for insert
to authenticated
with check (
    user_id = (select auth.uid())
    and status = 'open'
    and public.is_current_user_active()
);

drop policy if exists "Admins can update support ticket status"
    on public.support_tickets;
create policy "Admins can update support ticket status"
on public.support_tickets
for update
to authenticated
using (
    (select public.is_current_user_admin())
    and public.is_current_user_active()
)
with check (
    (select public.is_current_user_admin())
    and public.is_current_user_active()
);

revoke all on public.support_messages from public, anon, authenticated;
grant select, insert on public.support_messages to authenticated;

drop policy if exists "Ticket owners and admins can view support messages"
    on public.support_messages;
create policy "Ticket owners and admins can view support messages"
on public.support_messages
for select
to authenticated
using (
    exists (
        select 1
        from public.support_tickets as ticket
        where ticket.id = support_messages.ticket_id
          and (
              ticket.user_id = (select auth.uid())
              or (select public.is_current_user_admin())
          )
    )
);

drop policy if exists "Ticket owners and admins can reply to open tickets"
    on public.support_messages;
create policy "Ticket owners and admins can reply to open tickets"
on public.support_messages
for insert
to authenticated
with check (
    sender_id = (select auth.uid())
    and public.is_current_user_active()
    and exists (
        select 1
        from public.support_tickets as ticket
        where ticket.id = support_messages.ticket_id
          and ticket.status not in ('resolved', 'closed')
          and (
              (not is_admin and ticket.user_id = (select auth.uid()))
              or (is_admin and (select public.is_current_user_admin()))
          )
    )
);

commit;
