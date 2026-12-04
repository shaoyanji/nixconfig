-- HTTP POST
-- @openapi tag apps-write
-- @param role default null
-- The write an agent keeps the pipeline current with: status, stage, next
-- action. Documents and URLs stay unwritable. Role is optional — a null or
-- empty role keeps the current value, so the mail sync's calls change nothing
-- they do not name. `stage` is sent by the caller because the buckets are a
-- rule in `task apps:overview` and this database holds no copy of that rule.
update applications
set
  status      = :status,
  stage       = :stage,
  next_action = :next_action,
  role        = coalesce(nullif(:role, ''), role),
  updated_at  = now()
where id = :id
returning id, company, role, status, stage, next_action;
