-- Save an imported skill for later: installed archived, used by no chat until restored.
ALTER TABLE import_candidates ADD COLUMN target TEXT;
ALTER TABLE import_candidates DROP CONSTRAINT import_candidates_state_check;
ALTER TABLE import_candidates ADD CONSTRAINT import_candidates_state_check
    CHECK (state IN ('found','unresolved','installed','staged','approved','saved','rejected','dismissed'));
