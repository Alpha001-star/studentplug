-- Wallet rows are read-only to browser clients.
-- Trusted payment/payout server code must create and update ledger entries.

create table if not exists public.wallet_transactions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    transaction_type text not null check (transaction_type in ('credit', 'debit')),
    category text not null,
    amount_kobo bigint not null check (amount_kobo > 0),
    description text,
    status text not null default 'pending'
        check (status in ('pending', 'posted', 'failed', 'reversed')),
    created_at timestamptz not null default now()
);

create table if not exists public.withdrawal_requests (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    amount_kobo bigint not null check (amount_kobo > 0),
    status text not null default 'pending'
        check (status in ('pending', 'processing', 'paid', 'rejected', 'cancelled')),
    created_at timestamptz not null default now()
);

create index if not exists wallet_transactions_user_created_idx
    on public.wallet_transactions (user_id, created_at desc);

create index if not exists withdrawal_requests_user_status_idx
    on public.withdrawal_requests (user_id, status);

alter table public.wallet_transactions enable row level security;
alter table public.withdrawal_requests enable row level security;

revoke all on public.wallet_transactions from public, anon, authenticated;
grant select on public.wallet_transactions to authenticated;

revoke all on public.withdrawal_requests from public, anon, authenticated;
grant select on public.withdrawal_requests to authenticated;

drop policy if exists "Users can view their wallet transactions"
on public.wallet_transactions;

create policy "Users can view their wallet transactions"
on public.wallet_transactions
for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists "Users can view their withdrawal requests"
on public.withdrawal_requests;

create policy "Users can view their withdrawal requests"
on public.withdrawal_requests
for select
to authenticated
using (user_id = (select auth.uid()));
