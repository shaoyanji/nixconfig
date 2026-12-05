-- HTTP GET
-- @openapi tag mail-read
-- The body of one archived message. The list and search endpoints deliberately
-- return `body_length` instead of the text, so an agent that needs to read a
-- message asks for it here, one message at a time.
-- `direction` is the archive's own label, not a guess: the import writes
-- `{sent}` for mail this account sent and `{inbox}` for what arrived, so an
-- agent reading a body knows whose prose it is. 2026-12-05: a self-sent
-- application letter offered Tailscale as its employer because its own text
-- names the technology, and nothing in this response said the mail was ours.
select
  e.message_id,
  e.sender,
  e.subject,
  e.sent_at,
  e.body_plain,
  e.attachment_path,
  case when 'sent' = any(coalesce(e.labels, '{}')) then 'out' else 'in' end as direction
from emails e
where e.message_id = :message_id;
