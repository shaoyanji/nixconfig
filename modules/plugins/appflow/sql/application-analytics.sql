-- HTTP GET
-- @openapi tag apps-read
-- Job-search outcome analytics: the funnel, channel effectiveness and response
-- timing, reconstructed from linked mail. Population is every row that reached
-- applied or beyond; leads, scouts and parked rows are not outcomes.
with population as (
  select a.id, a.company, a.role, a.stage, a.status, a.language, a.category,
         a.apply_url, a.created_at
  from applications a
  where a.stage in ('applied','screening','interview','rejected','offer','manual','contacted','other')
    and coalesce(a.review_flag,'') <> 'duplicate'
),
mail as (
  select am.application_id,
         e.sent_at,
         e.sender,
         coalesce(e.subject,'') as subject,
         (e.sender ilike '%bountystash%' or e.sender ilike '%jisifu%' or e.sender ilike '%shaoyanji%') as outbound
  from application_mail am
  join emails e on e.message_id = am.message_id
),
facts as (
  select p.id, p.company, p.stage, p.language, p.category, p.apply_url,
    min(m.sent_at) filter (where m.outbound) as first_out,
    min(m.sent_at) filter (where not m.outbound) as first_in,
    bool_or(not m.outbound) as any_response,
    bool_or(not m.outbound and m.subject ~* '(interview|einladung|gespräch|teams|video call|phone screen|vorstellungsgespräch)') as interview_mail,
    bool_or(not m.outbound and m.subject ~* '(unfortunately|leider|absage|not move forward|not be moving|regret|other candidate|nicht weiter)') as rejection_mail,
    count(*) filter (where not m.outbound) as inbound_count
  from population p
  left join mail m on m.application_id = p.id
  group by p.id, p.company, p.stage, p.language, p.category, p.apply_url
),
classified as (
  select *,
    case
      when apply_url ~* 'greenhouse' or company ilike '%greenhouse%' then 'greenhouse'
      when apply_url ~* 'workable' then 'workable'
      when apply_url ~* 'smartrecruiters' then 'smartrecruiters'
      when apply_url ~* 'join\.com' then 'join'
      when apply_url ~* 'lever\.co' then 'lever'
      when apply_url ~* 'workday' then 'workday'
      when apply_url ~* 'linkedin' then 'linkedin'
      when apply_url is null then 'direct-email-or-unknown'
      else 'other-board'
    end as channel,
    stage in ('rejected') or coalesce(rejection_mail,false) as rejected,
    stage in ('interview') or coalesce(interview_mail,false) as interviewed,
    extract(epoch from (first_in - first_out))/86400.0 as days_to_response
  from facts
)
select json_build_object(
  'funnel', (select json_build_object(
     'total', count(*),
     'with_linked_mail', count(*) filter (where first_in is not null or first_out is not null),
     'any_response', count(*) filter (where any_response),
     'interviewed', count(*) filter (where interviewed),
     'rejected', count(*) filter (where rejected),
     'active_no_response', count(*) filter (where not coalesce(rejected,false) and not coalesce(any_response,false)),
     'response_rate', round(100.0*count(*) filter (where any_response)/nullif(count(*),0),1),
     'interview_rate', round(100.0*count(*) filter (where interviewed)/nullif(count(*),0),1)
   ) from classified),
  'by_channel', (select json_agg(json_build_object(
     'channel', channel, 'total', n, 'responses', resp, 'interviews', iv, 'rejections', rej,
     'response_rate', round(100.0*resp/n,1), 'interview_rate', round(100.0*iv/n,1)
   ) order by n desc) from (select channel, count(*) n, count(*) filter (where any_response) resp,
     count(*) filter (where interviewed) iv, count(*) filter (where rejected) rej
     from classified group by channel) c),
  'by_language', (select json_agg(json_build_object(
     'language', language, 'total', n, 'response_rate', round(100.0*resp/n,1), 'interview_rate', round(100.0*iv/n,1),
     'rejection_rate', round(100.0*rej/n,1)
   )) from (select coalesce(language,'?') language, count(*) n, count(*) filter (where any_response) resp,
     count(*) filter (where interviewed) iv, count(*) filter (where rejected) rej
     from classified group by coalesce(language,'?')) l),
  'timing', (select json_build_object(
     'avg_days_to_response', round(avg(days_to_response)::numeric,1),
     'median_days_to_response', round(percentile_cont(0.5) within group (order by days_to_response)::numeric,1),
     'avg_days_to_rejection', round(avg(days_to_response) filter (where rejected)::numeric,1)
   ) from classified where days_to_response is not null and days_to_response between 0 and 120),
  'generated_at', now()
);
