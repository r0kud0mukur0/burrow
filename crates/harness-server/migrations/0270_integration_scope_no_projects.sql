-- Deleting a project removes it from integration assignments. When it was the
-- only selected project, the assignment must become "no projects", not be
-- dropped: a missing row means "all projects" and would widen access.
-- Clients still choose all projects or 1-200 projects; only the server
-- stores an empty selection.
DO $$ DECLARE c TEXT; BEGIN
    FOR c IN SELECT conname FROM pg_constraint
             WHERE conrelid = 'integration_scopes'::regclass AND contype = 'c'
               AND pg_get_constraintdef(oid) LIKE '%cardinality%' LOOP
        EXECUTE format('ALTER TABLE integration_scopes DROP CONSTRAINT %I', c);
    END LOOP;
END $$;
ALTER TABLE integration_scopes ADD CONSTRAINT integration_scopes_projects_check
    CHECK ((all_projects AND cardinality(project_ids) = 0) OR (NOT all_projects AND cardinality(project_ids) <= 200));
