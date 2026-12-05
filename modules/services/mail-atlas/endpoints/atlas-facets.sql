-- HTTP GET
-- @openapi tag atlas-read
-- The working set as counts, in one call and with no parameters: an agent
-- choosing what to batch should not page fourteen thousand letters to learn the
-- shape of the queue. Every count is DISTINCT messages, like atlas-stats, so no
-- number here can be summed into a larger fact wearing the same word.
--
-- `boxes` is where the whole archive stands; `categories` and `tiers` are facets
-- of the working set only (box = inbox), because a facet over handled mail is
-- history rather than a decision; `actionsPending` and `commandsPending` are what
-- is waiting on an agent right now, and `oldestPendingMin` is the age that tells
-- a stopped queue from an empty one.
--
-- `tiers` counts open verdicts, not letters: two classifiers can both hold an
-- unresolved verdict on the same message, and hiding one would misreport the
-- queue.
with working as (
  select e.message_id
  from emails e
  left join mail_box b on b.message_id = e.message_id
  where coalesce(b.box, 'inbox') = 'inbox'
),
boxes as (
  select coalesce(b.box, 'inbox') as box, count(*)::int as letters
  from emails e
  left join mail_box b on b.message_id = e.message_id
  group by 1
),
categories as (
  select t.category, count(distinct et.message_id)::int as letters
  from email_tag et
  join mail_tag t on t.id = et.tag
  join working w on w.message_id = et.message_id
  group by t.category
),
tiers as (
  select tr.tier, tr.owner, count(*)::int as open
  from email_triage tr
  join working w on w.message_id = tr.message_id
  where tr.resolved_at is null
  group by tr.tier, tr.owner
)
select
  (select count(*)::int from emails) as letters,
  (select count(*)::int from working) as inbox,
  (select count(*)::int from mail_box where box = 'queued') as queued,
  (
    select count(*)::int
    from working w
    where not exists (
      select 1 from email_tag et where et.message_id = w.message_id
    )
  ) as untagged,
  coalesce(
    (
      select json_agg(json_build_object('box', box, 'letters', letters)
                      order by letters desc, box)
      from boxes
    ),
    '[]'::json
  ) as boxes,
  coalesce(
    (
      select json_agg(json_build_object('category', category, 'letters', letters)
                      order by letters desc, category)
      from categories
    ),
    '[]'::json
  ) as categories,
  coalesce(
    (
      select json_agg(json_build_object('tier', tier, 'owner', owner, 'open', open)
                      order by open desc, tier, owner)
      from tiers
    ),
    '[]'::json
  ) as tiers,
  (select count(*)::int from mail_action where status = 'pending') as actions_pending,
  (select count(*)::int from mail_command where status = 'pending') as commands_pending,
  (
    select coalesce(extract(epoch from now() - min(requested_at)) / 60, 0)::int
    from mail_action
    where status = 'pending'
  ) as oldest_pending_min;
