-- HTTP GET
-- @openapi tag atlas-read
-- Where to start. A count answers "how much is there"; this answers "which one
-- first", which is the question 9076 inbox letters actually pose. Four reasons,
-- and a letter may carry several:
--
--   pending        (5) a decision is recorded and not executed. The letter is no
--                      longer in the inbox — atlas-act moved it to `queued` — so
--                      it is included on the strength of the mail_action row.
--   no-sender-rule (3) no mail_tag_rule with field = 'sender' claims the address:
--                      a source this taxonomy has never seen.
--   new-thread     (2) no letter of the conversation carries a tag. Marked on the
--                      thread's representative only, so a 40-letter thread cannot
--                      fill the page with itself.
--   untagged       (1) this letter has no email_tag row at all.
--
-- One row per thread: the representative is the letter with a pending action,
-- else the newest, because a decision list that repeats one conversation is not
-- a place to start.
--
-- Order is the tier of the primary reason, not a sum of them: a letter that is
-- untagged and unknown and in a new thread is one problem (nobody has seen the
-- source), and letting three weak reasons outrank one strong one turns the page
-- into a pile. Tiers run pending, no-sender-rule, new-thread, untagged — how
-- much a person's judgment is worth at each step. Inside `pending` the longest
-- wait leads, because a letter queued for three hours is not improved by being
-- old news; every other tier leads with the newest, since unread mail is the
-- part a caller has not seen.
with boxes as (
  select
    e.id,
    e.message_id,
    e.thread_id,
    e.sender,
    e.subject,
    e.sent_at,
    coalesce(b.box, 'inbox') as box
  from emails e
  left join mail_box b on b.message_id = e.message_id
),
pending as (
  select
    a.message_id,
    count(*)::int as n,
    min(a.requested_at) as since,
    min(a.kind) as kind
  from mail_action a
  where a.status = 'pending'
  group by a.message_id
),
candidate as (
  select
    b.*,
    coalesce(p.n, 0) as pending,
    p.since as pending_since,
    p.kind as pending_kind,
    row_number() over (
      partition by coalesce(nullif(b.thread_id, ''), b.message_id)
      order by (p.n is not null) desc, b.sent_at desc nulls last, b.id desc
    ) as pick
  from boxes b
  left join pending p on p.message_id = b.message_id
  where b.box = 'inbox'
     or p.n is not null
),
tagged as (
  select et.message_id, count(*)::int as n
  from email_tag et
  group by et.message_id
),
threads as (
  select
    e.thread_id,
    count(distinct e.message_id)::int as letters,
    count(et.message_id)::int as tagged_letters
  from emails e
  left join email_tag et on et.message_id = e.message_id
  where coalesce(e.thread_id, '') <> ''
  group by e.thread_id
),
scored as (
  select
    c.*,
    coalesce(t.n, 0) as tags,
    coalesce(th.letters, 1) as thread_letters,
    coalesce(th.tagged_letters, 0) as thread_tagged,
    exists (
      select 1
      from mail_tag_rule r
      where r.field = 'sender'
        and lower(coalesce(c.sender, '')) like r.pattern
    ) as sender_known
  from candidate c
  left join tagged t on t.message_id = c.message_id
  left join threads th on th.thread_id = c.thread_id
  where c.pick = 1
),
reasoned as (
  select
    s.*,
    (case
      when s.pending > 0 then 1
      when not s.sender_known then 2
      when s.thread_tagged = 0 and s.thread_letters > 1 then 3
      else 4
    end) as rank
  from scored s
)
select
  r.id,
  r.message_id,
  r.thread_id,
  r.sender,
  r.subject,
  r.sent_at,
  r.box,
  (case
    when r.pending > 0 then 'pending'
    when not r.sender_known then 'no-sender-rule'
    when r.thread_tagged = 0 and r.thread_letters > 1 then 'new-thread'
    else 'untagged'
  end) as reason,
  (case
    when r.pending > 0 then
      r.pending_kind || ' waited '
      || greatest(extract(epoch from now() - r.pending_since) / 60, 0)::int || 'm'
    when not r.sender_known then
      'no sender rule for '
      || coalesce(
        nullif(split_part(regexp_replace(coalesce(r.sender, ''), '^.*<', ''), '>', 1), ''),
        nullif(r.sender, ''),
        'an unnamed sender'
      )
    when r.thread_tagged = 0 and r.thread_letters > 1 then
      r.thread_letters || '-letter thread, none tagged'
    else 'no tag on the letter'
  end) as detail,
  to_json(array_remove(array[
    case when r.pending > 0 then 'pending' end,
    case when not r.sender_known then 'no-sender-rule' end,
    case when r.thread_tagged = 0 and r.thread_letters > 1 then 'new-thread' end,
    case when r.tags = 0 then 'untagged' end
  ], null)) as reasons,
  r.rank,
  r.pending_since
from reasoned r
order by
  r.rank,
  (case when r.pending > 0 then r.pending_since end) asc nulls last,
  r.sent_at desc nulls last,
  r.id desc
limit greatest(:lim, 1);
