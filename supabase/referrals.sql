begin;

alter table public.profiles
    add column if not exists referral_code text,
    add column if not exists referred_by uuid references public.profiles(id) on delete set null;

create unique index if not exists profiles_referral_code_idx
    on public.profiles (referral_code)
    where referral_code is not null;

create or replace function public.generate_referral_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
    candidate text;
begin
    loop
        candidate := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
        if not exists (
            select 1
            from public.profiles
            where referral_code = candidate
        ) then
            return candidate;
        end if;
    end loop;
end;
$$;

create or replace function public.ensure_profile_referral_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.referral_code is null or btrim(new.referral_code) = '' then
        new.referral_code := public.generate_referral_code();
    end if;
    return new;
end;
$$;

drop trigger if exists ensure_profile_referral_code on public.profiles;
create trigger ensure_profile_referral_code
before insert or update of referral_code
on public.profiles
for each row
execute function public.ensure_profile_referral_code();

update public.profiles
set referral_code = public.generate_referral_code()
where referral_code is null;

create table if not exists public.referrals (
    id uuid primary key default gen_random_uuid(),
    referrer_id uuid not null references public.profiles(id) on delete cascade,
    referred_user_id uuid not null references public.profiles(id) on delete cascade,
    status text not null default 'pending'
        check (status in ('pending', 'qualified', 'rewarded', 'rejected')),
    reward_amount_kobo bigint not null default 0
        check (reward_amount_kobo >= 0),
    created_at timestamptz not null default now(),
    constraint referrals_distinct_users check (referrer_id <> referred_user_id),
    constraint referrals_unique_referred_user unique (referred_user_id)
);

create index if not exists referrals_referrer_created_idx
    on public.referrals (referrer_id, created_at desc);

alter table public.referrals enable row level security;

revoke all on public.referrals from public, anon, authenticated;
grant select on public.referrals to authenticated;

drop policy if exists "Users can view their referrals"
    on public.referrals;
create policy "Users can view their referrals"
on public.referrals
for select
to authenticated
using (referrer_id = (select auth.uid()));

create or replace function public.claim_referral(p_referral_code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    current_user_id uuid := (select auth.uid());
    referrer_id uuid;
begin
    if current_user_id is null
        or p_referral_code is null
        or btrim(p_referral_code) = '' then
        return false;
    end if;

    select id
    into referrer_id
    from public.profiles
    where upper(referral_code) = upper(btrim(p_referral_code))
    limit 1;

    if referrer_id is null or referrer_id = current_user_id then
        return false;
    end if;

    update public.profiles
    set referred_by = referrer_id
    where id = current_user_id
      and referred_by is null;

    insert into public.referrals (
        referrer_id,
        referred_user_id,
        status
    )
    values (
        referrer_id,
        current_user_id,
        'pending'
    )
    on conflict (referred_user_id) do nothing;

    return true;
end;
$$;

revoke all on function public.claim_referral(text) from public, anon;
grant execute on function public.claim_referral(text) to authenticated;

create or replace function public.apply_studentplug_referral(p_referral_code text)
returns boolean
language sql
security definer
set search_path = ''
as $$
    select public.claim_referral(p_referral_code);
$$;

revoke all on function public.apply_studentplug_referral(text) from public, anon;
grant execute on function public.apply_studentplug_referral(text) to authenticated;

commit;
