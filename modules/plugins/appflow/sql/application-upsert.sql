-- HTTP POST
-- @openapi tag apps-write
-- One application record, as the workflow's `data/applications.json` carries it.
-- The body must carry every parameter below (a missing key is a 404), so a client
-- sends nulls rather than omitting fields — and null is how it says "I did not
-- name this field": on the text a person writes (notes, the folder, the three
-- artifact URLs, gmail) it keeps the stored value, because the hourly import of
-- `applications.json` pads an absent key with null and blanked the notes a packet
-- had written. An empty string is still the explicit clear. The measured
-- three-way contract: absent key is a 404, null keeps the stored value, empty
-- string clears it.
--
-- `stage` is computed by the caller from the same rules `task apps:overview`
-- applies; the row keeps the verbatim `status` beside it so nothing is lost.
insert into applications (
  id, company, role, category, language, fit, status, stage,
  next_action, apply_url, cover_letter_url, resume_url, gmail, review_flag,
  notes, folder_path, message_id, recruiter_email, created_at, updated_at, origin
)
values (
  :id, :company, :role,
  coalesce(nullif(:category, ''), 'other'),
  coalesce(nullif(:language, ''), 'en'),
  :fit::smallint,
  coalesce(:status, ''),
  coalesce(nullif(:stage, ''), 'other'),
  nullif(:next_action, ''), :apply_url,
  :cover_letter_url, :resume_url,
  :gmail, nullif(:review_flag, ''), :notes,
  :folder_path, nullif(:message_id, ''),
  nullif(:recruiter_email, ''),
  nullif(:created_at, '')::timestamptz,
  nullif(:updated_at, '')::timestamptz,
  coalesce(nullif(:origin, ''), 'import')
)
on conflict (id) do update set
  company          = excluded.company,
  role             = excluded.role,
  category         = excluded.category,
  language         = excluded.language,
  fit              = excluded.fit,
  status           = excluded.status,
  stage            = excluded.stage,
  next_action      = excluded.next_action,
  apply_url        = coalesce(excluded.apply_url, applications.apply_url),
  cover_letter_url = coalesce(excluded.cover_letter_url, applications.cover_letter_url),
  resume_url       = coalesce(excluded.resume_url, applications.resume_url),
  gmail            = coalesce(excluded.gmail, applications.gmail),
  review_flag      = excluded.review_flag,
  notes            = coalesce(excluded.notes, applications.notes),
  folder_path      = coalesce(excluded.folder_path, applications.folder_path),
  message_id       = coalesce(excluded.message_id, applications.message_id),
  recruiter_email  = coalesce(excluded.recruiter_email, applications.recruiter_email),
  created_at       = coalesce(excluded.created_at, applications.created_at),
  updated_at       = coalesce(excluded.updated_at, applications.updated_at),
  -- A discovered row that the workflow later exported is confirmed, never the
  -- other way round: only an import may promote the origin.
  origin           = case
    when excluded.origin = 'import' then 'import'
    else applications.origin
  end,
  imported_at      = now()
returning id, company, stage;
