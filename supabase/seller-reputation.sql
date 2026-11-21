begin;

-- Only aggregate data is exposed; the view owner reads published reviews across sellers.
create or replace view public.seller_reputation
with (security_invoker = false)
as
with review_stats as (
    select
        seller_id,
        count(*) as total_reviews,
        round(avg(rating)::numeric, 2) as average_rating,
        count(*) filter (where rating = 5) as five_star_reviews
    from public.service_reviews
    where status = 'published'
    group by seller_id
),
seller_list as (
    select seller_id
    from public.services
    where status = 'active'

    union

    select seller_id
    from review_stats
)
select
    s.seller_id,
    coalesce(r.total_reviews, 0) as total_reviews,
    coalesce(r.average_rating, 0) as average_rating,
    coalesce(r.five_star_reviews, 0) as five_star_reviews
from seller_list as s
left join review_stats as r
    on r.seller_id = s.seller_id;

revoke all on public.seller_reputation from public, anon, authenticated;
grant select on public.seller_reputation to authenticated;

commit;
