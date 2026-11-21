begin;

create or replace function public.get_studentplug_admin_analytics()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    result jsonb;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    select jsonb_build_object(
        'users', jsonb_build_object(
            'total', (select count(*) from public.profiles),
            'students', (select count(*) from public.profiles where role = 'student'),
            'employers', (select count(*) from public.profiles where role = 'employer'),
            'admins', (select count(*) from public.profiles where role = 'admin')
        ),
        'jobs', jsonb_build_object(
            'total', (select count(*) from public.jobs),
            'active', (select count(*) from public.jobs where status = 'active'),
            'closed', (select count(*) from public.jobs where status = 'closed'),
            'draft', (select count(*) from public.jobs where status = 'draft')
        ),
        'applications', jsonb_build_object(
            'total', (select count(*) from public.applications),
            'pending', (select count(*) from public.applications where status in ('pending', 'reviewing')),
            'accepted', (select count(*) from public.applications where status in ('accepted', 'approved', 'hired')),
            'rejected', (select count(*) from public.applications where status = 'rejected')
        ),
        'services', jsonb_build_object(
            'total', (select count(*) from public.services),
            'active', (select count(*) from public.services where status = 'active'),
            'paused', (select count(*) from public.services where status = 'paused'),
            'removed', (select count(*) from public.services where status = 'removed')
        ),
        'payments', jsonb_build_object(
            'volume_kobo', (
                select coalesce(sum(gross_amount_kobo), 0)
                from public.service_order_payments
                where status in ('held', 'disputed', 'released')
            ),
            'total', (select count(*) from public.service_order_payment_intents),
            'failed', (
                select count(*)
                from public.service_order_payment_intents
                where status = 'initialized'
            )
        ),
        'wallet', jsonb_build_object(
            'accounts', (
                select count(distinct user_id)
                from public.wallet_transactions
            ),
            'total_credits_kobo', (
                select coalesce(sum(amount_kobo), 0)
                from public.wallet_transactions
                where transaction_type = 'credit' and status = 'posted'
            ),
            'total_debits_kobo', (
                select coalesce(sum(amount_kobo), 0)
                from public.wallet_transactions
                where transaction_type = 'debit' and status = 'posted'
            )
        ),
        'withdrawals', jsonb_build_object(
            'amount_kobo', (
                select coalesce(sum(amount_kobo), 0)
                from public.withdrawal_requests
                where status = 'paid'
            ),
            'pending', (
                select count(*)
                from public.withdrawal_requests
                where status in ('pending', 'processing')
            )
        ),
        'growth', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'month', to_char(month_start, 'YYYY-MM-DD'),
                    'registrations', registration_count
                )
                order by month_start
            )
            from (
                select
                    date_trunc('month', created_at) as month_start,
                    count(*)::integer as registration_count
                from public.profiles
                where created_at >= date_trunc('month', now()) - interval '5 months'
                group by date_trunc('month', created_at)
            ) as growth_rows
        ), '[]'::jsonb)
    ) into result;

    return result;
end;
$$;

alter function public.get_studentplug_admin_analytics() owner to postgres;
revoke all on function public.get_studentplug_admin_analytics() from public, anon;
grant execute on function public.get_studentplug_admin_analytics() to authenticated;

commit;
