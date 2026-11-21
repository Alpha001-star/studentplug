begin;

create or replace function public.admin_get_studentplug_transaction_ledger(
    p_limit integer default 500
)
returns table (
    id text,
    transaction_type text,
    category text,
    amount_kobo bigint,
    status text,
    user_id uuid,
    user_name text,
    user_email text,
    reference text,
    description text,
    created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    return query
    with ledger as (
        select
            wallet.id::text,
            wallet.transaction_type,
            wallet.category,
            wallet.amount_kobo,
            wallet.status,
            wallet.user_id,
            wallet.payment_reference,
            coalesce(wallet.description, 'Wallet transaction') as description,
            wallet.created_at
        from public.wallet_transactions as wallet

        union all

        select
            withdrawal.id::text,
            'debit'::text,
            'withdrawal_request'::text,
            withdrawal.amount_kobo,
            withdrawal.status,
            withdrawal.user_id,
            null::text,
            'Withdrawal request'::text,
            withdrawal.created_at
        from public.withdrawal_requests as withdrawal

        union all

        select
            payment.id::text,
            'credit'::text,
            'service_order_payment'::text,
            payment.gross_amount_kobo,
            payment.status,
            payment.buyer_id,
            payment.payment_reference,
            'Service order payment'::text,
            payment.created_at
        from public.service_order_payments as payment

        union all

        select
            intent.id::text,
            'deposit'::text,
            'payment_intent'::text,
            intent.gross_amount_kobo,
            intent.status,
            intent.buyer_id,
            intent.payment_reference,
            'Payment intent'::text,
            intent.created_at
        from public.service_order_payment_intents as intent
    )
    select
        ledger.id,
        ledger.transaction_type,
        ledger.category,
        ledger.amount_kobo,
        ledger.status,
        ledger.user_id,
        coalesce(profile.full_name, 'Unknown User') as user_name,
        coalesce(profile.email, 'Unavailable') as user_email,
        ledger.payment_reference,
        ledger.description,
        ledger.created_at
    from ledger
    left join public.profiles as profile
      on profile.id = ledger.user_id
    order by ledger.created_at desc
    limit least(greatest(coalesce(p_limit, 500), 1), 500);
end;
$$;

alter function public.admin_get_studentplug_transaction_ledger(integer) owner to postgres;
revoke all on function public.admin_get_studentplug_transaction_ledger(integer) from public, anon;
grant execute on function public.admin_get_studentplug_transaction_ledger(integer) to authenticated;

commit;
