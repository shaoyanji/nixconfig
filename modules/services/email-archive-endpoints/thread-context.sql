-- HTTP GET
-- @openapi tag mail-read
-- Sent-mail context for one inbound message, plus the application rows already
-- linked to those sent rows. The caller passes all three selectors; empty
-- strings disable the ones it does not know. Subject matching ignores reply and
-- forwarding prefixes, because Gmail threads often change only that prefix.
with input as (
  select
    nullif(:sender, '') as sender,
    nullif(:subject, '') as subject,
    nullif(:thread_id, '') as thread_id
), normalised as (
  select
    s.*,
    lower(btrim(regexp_replace(coalesce(s.subject, ''), '^\s*((re|aw|fwd?)\s*:\s*)+', '', 'i'))) as normal_subject
  from emails s
  where coalesce(s.labels, '{}') @> array['sent']::text[]
     or coalesce(s.labels, '{}') @> array['[Gmail]/Sent Mail']::text[]
), matches as (
  select n.*
  from normalised n
  cross join input i
  where
    (i.thread_id is not null and (n.thread_id = i.thread_id or n.message_id = i.thread_id))
    or (
      i.subject is not null
      and n.normal_subject = lower(btrim(regexp_replace(i.subject, '^\s*((re|aw|fwd?)\s*:\s*)+', '', 'i')))
      and (
        i.sender is null
        or array_to_string(coalesce(n.recipients, '{}'), ',') ilike '%' || i.sender || '%'
      )
    )
    or (
      i.subject is null
      and i.sender is not null
      and array_to_string(coalesce(n.recipients, '{}'), ',') ilike '%' || i.sender || '%'
    )
)
select
  m.message_id,
  m.thread_id,
  m.sender,
  m.recipients,
  m.subject,
  m.sent_at,
  length(coalesce(m.body_plain, '')) as body_length,
  coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', a.id,
        'company', a.company,
        'role', a.role,
        'stage', a.stage,
        'status', a.status,
        'nextAction', a.next_action,
        'matchedBy', am.matched_by,
        'confidence', am.confidence
      )
      order by a.updated_at desc nulls last
    ) filter (where a.id is not null),
    '[]'::jsonb
  ) as applications
from matches m
left join application_mail am on am.message_id = m.message_id
left join applications a on a.id = am.application_id
group by m.message_id, m.thread_id, m.sender, m.recipients, m.subject, m.sent_at, m.body_plain
order by m.sent_at desc nulls last
limit 20;
