-- HTTP POST
-- @openapi tag apps-write
-- @param apply_url default null
-- @param cover_letter_url default null
-- @param resume_url default null
-- @param gmail default null
-- @param notes default null
-- @param folder_path default null
-- @param message_id default null
-- @param recruiter_email default null
-- @param created_at default null
-- @param updated_at default null
-- @param category default null
-- @param language default null
-- @param next_action default null
-- @param review_flag default null
-- @param origin default null
-- One application record. Annotated keys are optional: omitted binds null and
-- keeps the stored value on conflict (a new row takes the SQL default); empty
-- string clears. Unannotated keys stay required — a missing one is a 404.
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
  category         = case when :category is null then applications.category
                       else coalesce(nullif(:category, ''), 'other') end,
  language         = case when :language is null then applications.language
                       else coalesce(nullif(:language, ''), 'en') end,
  fit              = excluded.fit,
  status           = excluded.status,
  stage            = excluded.stage,
  next_action      = case when :next_action is null then applications.next_action
                       else nullif(:next_action, '') end,
  apply_url        = coalesce(excluded.apply_url, applications.apply_url),
  cover_letter_url = coalesce(excluded.cover_letter_url, applications.cover_letter_url),
  resume_url       = coalesce(excluded.resume_url, applications.resume_url),
  gmail            = coalesce(excluded.gmail, applications.gmail),
  review_flag      = case when :review_flag is null then applications.review_flag
                       else nullif(:review_flag, '') end,
  notes            = coalesce(excluded.notes, applications.notes),
  folder_path      = coalesce(excluded.folder_path, applications.folder_path),
  message_id       = coalesce(excluded.message_id, applications.message_id),
  recruiter_email  = coalesce(excluded.recruiter_email, applications.recruiter_email),
  created_at       = coalesce(excluded.created_at, applications.created_at),
  updated_at       = coalesce(excluded.updated_at, applications.updated_at),
  -- only an import may promote the origin; null never matches, so an omitted
  -- key keeps the stored value by the same three-valued logic.
  origin           = case
    when :origin = 'import' then 'import'
    else applications.origin
  end,
  imported_at      = now()
returning id, company, stage;
