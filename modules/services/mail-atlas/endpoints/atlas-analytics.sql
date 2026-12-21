-- HTTP GET
-- @openapi tag atlas-read
-- The atlas as aggregates rather than letters: sender domains, taxonomy tags,
-- triage verdicts, attachment shape and daily timeline buckets. `days=0` means
-- the whole archive; otherwise the window is measured from now. `lim` caps each
-- ranked breakdown while the timeline remains bounded at 180 buckets.
--
-- Beyond the archive shape this answers questions a mail client does not:
-- how much triage is still open and how long it waits, what the person did
-- with their letters (requested/done/dismissed and the median close time),
-- the deal surface (orders, invoices, receipts, marketplaces), the job-search
-- surface (applications, threads that reached interview, recruiters) and how
-- ready the archive is to be searched (tagged share, category coverage, last
-- tagger run). Every count is DISTINCT messages unless the field says
-- otherwise.
with windowed as (
  select e.*
  from emails e
  where coalesce(:days, 0) = 0
     or e.sent_at >= now() - make_interval(days => greatest(coalesce(:days, 0), 0))
), domains as (
  select coalesce(lower(nullif(split_part(split_part(regexp_replace(coalesce(sender, ''), '^.*<', ''), '>', 1), '@', 2), '')), 'unknown') as domain,
         count(*)::int as letters,
         count(attachment_path)::int as attachments
  from windowed
  group by 1
  order by letters desc, domain
  limit greatest(coalesce(:lim, 10), 1)
), tags as (
  select et.tag, count(distinct et.message_id)::int as letters
  from email_tag et
  join windowed e on e.message_id = et.message_id
  group by et.tag
  order by letters desc, et.tag
  limit greatest(coalesce(:lim, 10), 1)
), triage as (
  select tr.tier, tr.owner, count(*)::int as verdicts,
         count(*) filter (where tr.resolved_at is null)::int as open
  from email_triage tr
  join windowed e on e.message_id = tr.message_id
  group by tr.tier, tr.owner
  order by verdicts desc, tr.tier, tr.owner
  limit greatest(coalesce(:lim, 10), 1)
), timeline as (
  select date_trunc('day', coalesce(sent_at, now()))::date as day,
         count(*)::int as letters,
         count(attachment_path)::int as attachments
  from windowed
  group by 1
  order by 1 desc
  limit 180
), totals as (
  select count(*)::int as letters,
         count(distinct coalesce(nullif(thread_id, ''), message_id))::int as threads,
         count(attachment_path)::int as attachments,
         count(distinct sender)::int as senders
  from windowed
), triage_summary as (
  select count(*)::int as verdicts,
         count(*) filter (where tr.resolved_at is null)::int as open,
         count(*) filter (where tr.resolved_at is not null)::int as resolved,
         coalesce(round((percentile_cont(0.5) within group (
           order by extract(epoch from (tr.resolved_at - tr.decided_at)) / 3600
         ) filter (where tr.resolved_at is not null))::numeric, 1), 0) as "medianResolveH",
         coalesce(round((max(extract(epoch from now() - tr.decided_at)) filter (where tr.resolved_at is null) / 3600)::numeric, 1), 0) as "oldestOpenH"
  from email_triage tr
  join windowed e on e.message_id = tr.message_id
), handling as (
  select count(*)::int as requested,
         count(*) filter (where a.status = 'pending')::int as pending,
         count(*) filter (where a.status = 'done')::int as done,
         count(*) filter (where a.status = 'dismissed')::int as dismissed,
         coalesce(round((percentile_cont(0.5) within group (
           order by extract(epoch from (a.closed_at - a.requested_at)) / 60
         ) filter (where a.closed_at is not null))::numeric, 1), 0) as "medianCloseMin"
  from mail_action a
  join windowed e on e.message_id = a.message_id
), action_kinds as (
  select a.kind,
         count(*)::int as requested,
         count(*) filter (where a.status = 'pending')::int as pending,
         count(*) filter (where a.status = 'done')::int as done,
         count(*) filter (where a.status = 'dismissed')::int as dismissed
  from mail_action a
  join windowed e on e.message_id = a.message_id
  group by a.kind
  order by requested desc, a.kind
  limit greatest(coalesce(:lim, 10), 1)
), deal_summary as (
  select count(distinct et.message_id)::int as letters,
         count(distinct et.tag)::int as facets
  from email_tag et
  join windowed e on e.message_id = et.message_id
  where et.tag in ('order', 'invoice', 'receipt', 'marketplace', 'shipping', 'billing', 'banking')
), deal_tags as (
  select et.tag, count(distinct et.message_id)::int as letters
  from email_tag et
  join windowed e on e.message_id = et.message_id
  where et.tag in ('order', 'invoice', 'receipt', 'marketplace', 'shipping', 'billing', 'banking')
  group by et.tag
  order by letters desc, et.tag
  limit greatest(coalesce(:lim, 10), 1)
), deal_domains as (
  select coalesce(lower(nullif(split_part(split_part(regexp_replace(coalesce(e.sender, ''), '^.*<', ''), '>', 1), '@', 2), '')), 'unknown') as domain,
         count(distinct et.message_id)::int as letters
  from email_tag et
  join windowed e on e.message_id = et.message_id
  where et.tag in ('order', 'invoice', 'receipt', 'marketplace', 'shipping', 'billing', 'banking')
  group by 1
  order by letters desc, domain
  limit greatest(coalesce(:lim, 10), 1)
), career_summary as (
  select count(distinct et.message_id) filter (where et.tag = 'job-application')::int as applications,
         count(distinct coalesce(nullif(e.thread_id, ''), e.message_id)) filter (where et.tag = 'job-application')::int as "applicationThreads",
         count(distinct et.message_id) filter (where et.tag = 'interview')::int as interviews,
         count(distinct coalesce(nullif(e.thread_id, ''), e.message_id)) filter (where et.tag = 'interview')::int as "interviewThreads",
         count(distinct et.message_id) filter (where et.tag = 'recruiter')::int as recruiters
  from email_tag et
  join windowed e on e.message_id = et.message_id
  where et.tag in ('job-application', 'interview', 'recruiter')
), career_tags as (
  select et.tag,
         count(distinct et.message_id)::int as letters,
         count(distinct coalesce(nullif(e.thread_id, ''), e.message_id))::int as threads
  from email_tag et
  join windowed e on e.message_id = et.message_id
  where et.tag in ('job-application', 'interview', 'recruiter')
  group by et.tag
  order by letters desc, et.tag
  limit greatest(coalesce(:lim, 10), 1)
), career_answered as (
  select count(*)::int as "interviewAfterApplication"
  from (
    select coalesce(nullif(e.thread_id, ''), e.message_id) as thread
    from email_tag et
    join windowed e on e.message_id = et.message_id
    where et.tag in ('job-application', 'interview')
    group by 1
    having count(distinct et.message_id) filter (where et.tag = 'job-application') > 0
       and count(distinct et.message_id) filter (where et.tag = 'interview') > 0
  ) threads
), coverage as (
  select (select count(*)::int from windowed) as letters,
         (select count(distinct et.message_id)::int
          from email_tag et join windowed e on e.message_id = et.message_id) as tagged,
         (select count(*)::int from windowed e
          where not exists (select 1 from email_tag et where et.message_id = e.message_id)) as untagged,
         (select count(distinct t.category)::int
          from email_tag et join mail_tag t on t.id = et.tag
          join windowed e on e.message_id = et.message_id) as categories,
         (select max(et.tagged_at)
          from email_tag et join windowed e on e.message_id = et.message_id) as "lastTaggedAt"
)
select
  greatest(coalesce(:days, 0), 0) as days,
  now() as generated_at,
  (select row_to_json(totals) from totals) as totals,
  coalesce((select json_agg(row_to_json(domains)) from domains), '[]'::json) as domains,
  coalesce((select json_agg(row_to_json(tags)) from tags), '[]'::json) as tags,
  coalesce((select json_agg(row_to_json(triage)) from triage), '[]'::json) as triage,
  coalesce((select json_agg(row_to_json(timeline)) from (select * from timeline order by day asc) timeline), '[]'::json) as timeline,
  (select row_to_json(triage_summary) from triage_summary) as triage_summary,
  (select row_to_json(handling) from handling) as handling,
  coalesce((select json_agg(row_to_json(action_kinds)) from action_kinds), '[]'::json) as action_kinds,
  (select row_to_json(deal_summary) from deal_summary) as deal_summary,
  coalesce((select json_agg(row_to_json(deal_tags)) from deal_tags), '[]'::json) as deal_tags,
  coalesce((select json_agg(row_to_json(deal_domains)) from deal_domains), '[]'::json) as deal_domains,
  (select row_to_json(career_summary) from career_summary) as career_summary,
  coalesce((select json_agg(row_to_json(career_tags)) from career_tags), '[]'::json) as career_tags,
  (select row_to_json(career_answered) from career_answered) as career_answered,
  (select row_to_json(coverage) from coverage) as coverage;
