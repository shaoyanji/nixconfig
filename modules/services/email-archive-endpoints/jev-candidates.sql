-- HTTP GET
-- @openapi tag mail-read
-- The bounded unresolved triage queue a Jev router judges. `owner` empty means
-- every owner; `none` rows are included even when their tier is digest because
-- the absence of an owner is itself unresolved routing state.
--
-- Only inbound mail is a candidate: a row the sent importer stored, and a copy
-- of the mailbox's own outbound reply, are mail this account wrote. The relay
-- writes no Gmail Sent copy, so a relay-sent reply arrives labelled with the
-- source folder alone; the importer adds `sent` to it at ingest, and the
-- address test covers the copies stored before it learned to. The address list
-- is derived from the Sent folder's own senders, so a second account needs no
-- second list.
with own_address as (
  select distinct
    lower(btrim(coalesce(substring(sender from '<([^>]+)>'), coalesce(sender, '')))) as address
  from emails
  where coalesce(labels, '{}') @> array['sent']::text[]
    and btrim(coalesce(sender, '')) <> ''
)
select
  e.message_id,
  e.thread_id,
  e.sender,
  e.subject,
  e.sent_at,
  left(coalesce(e.body_plain, ''), 5000) as body_plain,
  length(coalesce(e.body_plain, '')) as body_length,
  t.tier,
  t.owner,
  t.reason,
  t.confidence,
  t.decided_at
from emails e
join lateral (
  select *
  from email_triage x
  where x.message_id = e.message_id
  order by x.decided_at desc
  limit 1
) t on true
where t.resolved_at is null
  and (t.tier in ('review', 'action') or t.owner = 'none')
  and not coalesce(e.labels, '{}') @> array['sent']::text[]
  and not exists (
    select 1
    from own_address o
    where o.address <> ''
      and o.address = lower(btrim(coalesce(
        substring(e.sender from '<([^>]+)>'), coalesce(e.sender, '')
      )))
  )
  -- NpgsqlRest binds an empty query parameter as NULL, so `:owner = ''` was
  -- never true and the documented "empty means every owner" returned nothing.
  and (coalesce(:owner, '') = '' or t.owner = :owner)
  and (:days <= 0 or e.sent_at is null or e.sent_at >= now() - make_interval(days => :days::int))
order by e.sent_at desc nulls last, e.id desc
limit :lim::int;
