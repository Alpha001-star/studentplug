begin;

create or replace function public.admin_get_studentplug_revenue()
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
        'platform_fee_percent', (
            select setting_value
            from public.platform_settings
            where setting_key = 'marketplace_fee_percent'
        ),
        'gross_order_volume_kobo', (
            select coalesce(sum(gross_amount_kobo), 0)
            from public.service_order_payments
        ),
        'commission_revenue_kobo', (
            select coalesce(sum(commission_amount_kobo), 0)
            from public.service_order_payments
        ),
        'seller_payouts_kobo', (
            select coalesce(sum(seller_net_kobo), 0)
            from public.service_order_payments
            where status = 'released'
        ),
        'held_commissions_kobo', (
            select coalesce(sum(commission_amount_kobo), 0)
            from public.service_order_payments
            where status = 'held'
        ),
        'disputed_commissions_kobo', (
            select coalesce(sum(commission_amount_kobo), 0)
            from public.service_order_payments
            where status = 'disputed'
        ),
        'completed_payments', (
            select count(*)
            from public.service_order_payments
            where status = 'released'
        ),
        'held_payments', (
            select count(*)
            from public.service_order_payments
            where status = 'held'
        ),
        'disputed_payments', (
            select count(*)
            from public.service_order_payments
            where status = 'disputed'
        )
    ) into result;

    return result;
end;
$$;

alter function public.admin_get_studentplug_revenue() owner to postgres;
revoke all on function public.admin_get_studentplug_revenue() from public, anon;
grant execute on function public.admin_get_studentplug_revenue() to authenticated;

commit;
