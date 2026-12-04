-- HTTP POST
-- @openapi tag apps-write
-- Sever one message from one application. The link table's rule is still that
-- a changed mind writes a fresher link — this endpoint exists for what a
-- second link cannot fix: one mail attributed to two rows that are both still
-- moving (the `discovered-*` twin the tracker hygiene gate names), where the
-- wrong twin keeps absorbing the thread. The twin-row report is
-- `task apps:unlink -- --report`; the verb is dry unless `--send` because a
-- cut link is the one write the archive cannot reconstruct from the mail.
delete from application_mail
where message_id = :message_id
  and application_id = :application_id
returning message_id, application_id, matched_by, confidence;
