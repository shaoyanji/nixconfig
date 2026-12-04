-- HTTP POST
-- @openapi tag apps-write
-- The write an agent needs to keep the pipeline current from mail: status, the
-- stage derived from it, and the next action. Documents and URLs stay
-- unwritable here — a status change must not rewrite them. Role is the one
-- exception since 2026-12-04: the placeholder-hygiene class (role=undiscovered
-- on rows mail proves real) has no other write path, and an empty role keeps
-- the current value, so the mail sync's calls change nothing they do not name.
--
-- `stage` is sent by the caller rather than derived, because the buckets are a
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
