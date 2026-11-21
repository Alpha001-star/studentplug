begin;

alter table public.notifications
    drop constraint if exists notifications_event_type_check;
alter table public.notifications
    add constraint notifications_event_type_check
    check (event_type in (
        'message',
        'application',
        'order',
        'wallet',
        'referral',
        'verification',
        'fraud_alert',
        'dispute',
        'referral_reward'
    ));

create or replace function public.notify_referral_reward_decision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    title text;
    message text;
begin
    if new.status is distinct from old.status then
        if new.status = 'approved' then
            title := 'Referral reward approved';
            message := 'Your referral reward was approved and is awaiting payout.';
        elsif new.status = 'rejected' then
            title := 'Referral reward rejected';
            message := coalesce(
                nullif(btrim(new.admin_note), ''),
                'Your referral reward claim was rejected after review.'
            );
        elsif new.status = 'paid' then
            title := 'Referral reward paid';
            message := 'Your referral reward has been credited to your wallet.';
        else
            return new;
        end if;

        insert into public.notifications (
            user_id,
            event_type,
            title,
            message,
            metadata
        )
        values (
            new.student_id,
            'referral_reward',
            title,
            message,
            jsonb_build_object(
                'claim_id', new.id,
                'referral_id', new.referral_id,
                'amount_kobo', new.amount_kobo,
                'status', new.status
            )
        );
    end if;

    return new;
end;
$$;

alter function public.notify_referral_reward_decision() owner to postgres;
revoke all on function public.notify_referral_reward_decision() from public, anon, authenticated;

drop trigger if exists notify_referral_reward_decision on public.referral_reward_claims;
create trigger notify_referral_reward_decision
after update of status
on public.referral_reward_claims
for each row execute function public.notify_referral_reward_decision();

commit;
