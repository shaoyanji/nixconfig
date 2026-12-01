-- HTTP GET
-- @openapi tag atlas-read
-- The newsletter batch, selected by the atlas taxonomy rather than by a triage
-- tier: `tier = 'digest'` is every receipt, shipping notice and store feed
-- (measured 2026-11-28: 4312 rows, 3047 unresolved), where the `newsletter` tag
-- is 348 messages and 25 in the last thirty days. A tier judges a message; a
-- rule tags it, and only the tag answers "what did I subscribe to".
--
-- `days` and `lim` have no defaults on purpose: NpgsqlRest never registers a
-- defaulted parameter, so `?days=` would be a 404 rather than a default.
select
  e.message_id,
  e.sent_at,
  e.sender,
  e.subject,
  length(coalesce(e.body_plain, '')) as body_length,
  coalesce(t.tier, '') as tier,
  coalesce(b.box, 'inbox') as box
from emails e
left join lateral (
  select *
  from email_triage x
  where x.message_id = e.message_id
  order by x.decided_at desc
  limit 1
) t on true
left join mail_box b on b.message_id = e.message_id
where exists (
  select 1
  from email_tag g
  where g.message_id = e.message_id
    and g.tag = 'newsletter'
)
  and e.sent_at >= now() - make_interval(days => :days::int)
  -- A letter that left the mailbox by other means is history, not a batch.
  and coalesce(b.box, 'inbox') <> 'gone'
order by e.sent_at desc nulls last, e.id desc
limit :lim;
