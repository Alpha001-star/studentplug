alter table public.wallet_transactions
    add column if not exists payment_reference text;

create unique index if not exists wallet_transactions_payment_reference_uidx
    on public.wallet_transactions (payment_reference);

create or replace function public.credit_paystack_wallet_deposit(
    p_user_id uuid,
    p_reference text,
    p_amount_kobo bigint
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    existing public.wallet_transactions%rowtype;
    inserted_id uuid;
begin
    if p_user_id is null
        or p_reference is null
        or btrim(p_reference) = ''
        or length(p_reference) > 100
        or p_amount_kobo is null
        or p_amount_kobo < 10000
    then
        raise exception 'Invalid Paystack wallet deposit details.'
            using errcode = '22023';
    end if;

    select *
    into existing
    from public.wallet_transactions
    where payment_reference = p_reference
    for update;

    if found then
        if existing.user_id <> p_user_id
            or existing.amount_kobo <> p_amount_kobo
            or existing.transaction_type <> 'credit'
            or existing.category <> 'wallet_deposit'
            or existing.status <> 'posted'
        then
            raise exception 'Payment reference was already used with different details.'
                using errcode = '23505';
        end if;

        return false;
    end if;

    insert into public.wallet_transactions (
        user_id,
        transaction_type,
        category,
        amount_kobo,
        description,
        status,
        payment_reference
    )
    values (
        p_user_id,
        'credit',
        'wallet_deposit',
        p_amount_kobo,
        'Wallet deposit via Paystack',
        'posted',
        p_reference
    )
    on conflict (payment_reference) do nothing
    returning id into inserted_id;

    if inserted_id is null then
        select *
        into existing
        from public.wallet_transactions
        where payment_reference = p_reference;

        if not found
            or existing.user_id <> p_user_id
            or existing.amount_kobo <> p_amount_kobo
            or existing.transaction_type <> 'credit'
            or existing.category <> 'wallet_deposit'
            or existing.status <> 'posted'
        then
            raise exception 'Payment reference was already used with different details.'
                using errcode = '23505';
        end if;

        return false;
    end if;

    return true;
end;
$$;

revoke all on function public.credit_paystack_wallet_deposit(uuid, text, bigint)
    from public, anon, authenticated;
grant execute on function public.credit_paystack_wallet_deposit(uuid, text, bigint)
    to service_role;
