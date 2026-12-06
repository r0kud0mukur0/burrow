-- Advisor fallback chain: up to three advisors tried in order. Each entry is an
-- engine model id, or `claude` / `codex` (optionally `claude:<model>`) for the
-- user's own signed-in CLI in their workspace. `model` stays as the first entry
-- for older clients; an empty list with a `model` set means just that model.
-- Each review records every attempt, so a fallback is never silent.

ALTER TABLE advisor_settings
    ADD COLUMN models TEXT[] NOT NULL DEFAULT '{}' CHECK (cardinality(models) <= 3);

ALTER TABLE advisor_reviews
    ADD COLUMN attempts JSONB NOT NULL DEFAULT '[]';
