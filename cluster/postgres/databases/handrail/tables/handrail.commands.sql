/*
 * Table: commands
 *
 * Description:
 *   Each button that was pressed: what it did step by step, what it printed, and how
 *   it ended. "verdict" is what a button that looks for a cause found out. "steps" has the label, state, note and seconds of each one.
 *
 * Modifications:
 *   Only by Handrail, several times while a command runs.
 */
CREATE TABLE IF NOT EXISTS handrail.commands (
    id UUID PRIMARY KEY,
    action TEXT NOT NULL,
    params JSONB NOT NULL DEFAULT '{}',
    title TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN ('running', 'done', 'failed', 'interrupted')),
    dry_run BOOLEAN NOT NULL DEFAULT FALSE,
    requested_by TEXT,
    started_at TIMESTAMPTZ NOT NULL,
    finished_at TIMESTAMPTZ,
    output TEXT NOT NULL DEFAULT '',
    error TEXT,
    verdict TEXT,
    steps JSONB NOT NULL DEFAULT '[]'
);
CREATE INDEX IF NOT EXISTS commands_started_at ON handrail.commands (started_at);
