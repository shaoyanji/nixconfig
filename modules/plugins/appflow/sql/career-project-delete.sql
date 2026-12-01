-- HTTP POST
-- @openapi tag apps-write
-- Remove one project from one language, for the same reason the role delete is
-- its own endpoint.
delete from career_project
where id = :id and language = :language
returning id, language;
