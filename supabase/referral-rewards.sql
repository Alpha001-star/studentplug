begin;

create table if not exists public.referral_reward_claims (
    id uuid primary key default gen_random_uuid(),
    referral_id uuid not null unique references public.referrals(id) on delete cascade,
    student_id uuid not null references auth.users(id) on delete cascade,
    amount_kobo bigint not null check (amount_kobo > 0),
    status text not null default 'pending'
        check (status in ('pending', 'approved', 'rejected', 'paid')),
    admin_note text check (admin_note is null or length(admin_note) <= 2000),
    reviewed_by uuid references auth.users(id) on delete set null,
    reviewed_at timestamptz,
    paid_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists referral_reward_claims_student_created_idx
    on public.referral_reward_claims (student_id, created_at desc);
create index if not exists referral_reward_claims_status_created_idx
    on public.referral_reward_claims (status, created_at desc);

alter table public.referral_reward_claims enable row level security;
revoke all on public.referral_reward_claims from public, anon, authenticated;
grant select on public.referral_reward_claims to authenticated;
grant all on public.referral_reward_claims to service_role;

drop policy if exists "Students can view their referral reward claims"
    on public.referral_reward_claims;
create policy "Students can view their referral reward claims"
on public.referral_reward_claims
for select
to authenticated
using (
    student_id = (select auth.uid())
    or (select public.is_current_user_admin())
);

create or replace function public.get_studentplug_referral_leaderboard(p_limit integer default 50)
returns table (
    rank_position bigint,
    referrer_id uuid,
    display_name text,
    successful_referrals bigint,
    rewarded_referrals bigint,
    reward_amount_kobo bigint
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with ranked as (
        select
            referral.referrer_id,
            coalesce(profile.full_name, 'StudentPlug User') as display_name,
            count(*) filter (
                where referral.status in ('qualified', 'rewarded')
            )::bigint as successful_referrals,
            count(*) filter (
                where referral.status = 'rewarded'
            )::bigint as rewarded_referrals,
            coalesce(sum(referral.reward_amount_kobo) filter (
                where referral.status = 'rewarded'
            ), 0)::bigint as reward_amount_kobo
        from public.referrals as referral
        join public.profiles as profile
          on profile.id = referral.referrer_id
        group by referral.referrer_id, profile.full_name
        having count(*) filter (
            where referral.status in ('qualified', 'rewarded')
        ) > 0
    )
    select
        row_number() over (
            order by ranked.successful_referrals desc,
                     ranked.reward_amount_kobo desc,
                     ranked.referrer_id
        )::bigint,
        ranked.referrer_id,
        ranked.display_name,
        ranked.successful_referrals,
        ranked.rewarded_referrals,
        ranked.reward_amount_kobo
    from ranked
    order by 1
    limit least(greatest(coalesce(p_limit, 50), 1), 100);
end;
$$;

alter function public.get_studentplug_referral_leaderboard(integer) owner to postgres;
revoke all on function public.get_studentplug_referral_leaderboard(integer) from public, anon;
grant execute on function public.get_studentplug_referral_leaderboard(integer) to anon, authenticated;

create or replace function public.admin_prepare_studentplug_referral_rewards(
    p_amount_kobo bigint default 50000
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    prepared_count integer := 0;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if p_amount_kobo is null or p_amount_kobo <= 0 then
        raise exception 'Reward amount must be greater than zero.';
    end if;

    insert into public.referral_reward_claims (
        referral_id,
        student_id,
        amount_kobo,
        status
    )
    select
        referral.id,
        referral.referrer_id,
        case
            when referral.reward_amount_kobo > 0
                then referral.reward_amount_kobo
            else p_amount_kobo
        end,
        'pending'
    from public.referrals as referral
    where referral.status = 'qualified'
      and not exists (
          select 1
          from public.referral_reward_claims as claim
          where claim.referral_id = referral.id
      );

    get diagnostics prepared_count = row_count;
    return prepared_count;
end;
$$;

alter function public.admin_prepare_studentplug_referral_rewards(bigint) owner to postgres;
revoke all on function public.admin_prepare_studentplug_referral_rewards(bigint) from public, anon;
grant execute on function public.admin_prepare_studentplug_referral_rewards(bigint) to authenticated;

create or replace function public.admin_review_studentplug_reward(
    p_claim_id uuid,
    p_decision text,
    p_note text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    claim_row public.referral_reward_claims%rowtype;
    normalized_note text := nullif(btrim(p_note), '');
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;
    if p_decision not in ('approved', 'rejected') then
        raise exception 'Choose approved or rejected.';
    end if;
    if normalized_note is not null and length(normalized_note) > 2000 then
        raise exception 'Administrator note must be 2000 characters or fewer.';
    end if;

    select * into claim_row
    from public.referral_reward_claims
    where id = p_claim_id
    for update;

    if not found then
        raise exception 'Reward claim was not found.';
    end if;
    if claim_row.status <> 'pending' then
        raise exception 'This reward claim has already been reviewed.';
    end if;

    update public.referral_reward_claims
    set
        status = p_decision,
        admin_note = normalized_note,
        reviewed_by = (select auth.uid()),
        reviewed_at = now(),
        updated_at = now()
    where id = p_claim_id;

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'referral_reward_' || p_decision,
        'referral_reward_claim',
        p_claim_id,
        jsonb_build_object(
            'student_id', claim_row.student_id,
            'referral_id', claim_row.referral_id,
            'amount_kobo', claim_row.amount_kobo,
            'admin_note', normalized_note
        )
    );

    return true;
end;
$$;

alter function public.admin_review_studentplug_reward(uuid, text, text) owner to postgres;
revoke all on function public.admin_review_studentplug_reward(uuid, text, text) from public, anon;
grant execute on function public.admin_review_studentplug_reward(uuid, text, text) to authenticated;

create or replace function public.admin_pay_studentplug_referral_reward(p_claim_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    claim_row public.referral_reward_claims%rowtype;
    ledger_reference text;
begin
    if not public.is_current_user_admin() then
        raise exception 'Administrator access required.';
    end if;

    select * into claim_row
    from public.referral_reward_claims
    where id = p_claim_id
    for update;

    if not found then
        raise exception 'Reward claim was not found.';
    end if;
    if claim_row.status <> 'approved' then
        raise exception 'Only approved reward claims can be paid.';
    end if;

    ledger_reference := 'REF-' || claim_row.referral_id::text;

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
        claim_row.student_id,
        'credit',
        'referral_reward',
        claim_row.amount_kobo,
        'Referral reward payment',
        'posted',
        ledger_reference
    )
    on conflict (payment_reference) do nothing;

    if not exists (
        select 1
        from public.wallet_transactions
        where payment_reference = ledger_reference
          and user_id = claim_row.student_id
          and transaction_type = 'credit'
          and amount_kobo = claim_row.amount_kobo
          and status = 'posted'
    ) then
        raise exception 'Referral reward wallet credit could not be recorded safely.';
    end if;

    update public.referral_reward_claims
    set
        status = 'paid',
        paid_at = now(),
        updated_at = now()
    where id = p_claim_id;

    update public.referrals
    set
        status = 'rewarded',
        reward_amount_kobo = claim_row.amount_kobo
    where id = claim_row.referral_id;

    insert into public.admin_audit_logs (
        admin_id,
        action,
        target_type,
        target_id,
        details
    )
    values (
        (select auth.uid()),
        'referral_reward_paid',
        'referral_reward_claim',
        p_claim_id,
        jsonb_build_object(
            'student_id', claim_row.student_id,
            'amount_kobo', claim_row.amount_kobo
        )
    );

    return true;
end;
$$;

alter function public.admin_pay_studentplug_referral_reward(uuid) owner to postgres;
revoke all on function public.admin_pay_studentplug_referral_reward(uuid) from public, anon;
grant execute on function public.admin_pay_studentplug_referral_reward(uuid) to authenticated;

commit;
