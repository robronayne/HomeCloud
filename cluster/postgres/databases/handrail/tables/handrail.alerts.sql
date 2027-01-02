/*
 * Table: alerts
 *
 * Description:
 *   Every alert that Alertmanager sent, also after it is over. The same alert at
 *   another time has the same fingerprint, and another starts_at. One with a
 *   closed_at was removed from the lists by hand. It may still be firing. With
 *   "resolved_by" in its annotations it was marked as resolved, and stays in that list.
 *
 * Modifications:
 *   Only by Handrail, when Alertmanager calls it.
 */
CREATE TABLE IF NOT EXISTS handrail.alerts (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    fingerprint TEXT NOT NULL,
    name TEXT NOT NULL,
    labels JSONB NOT NULL DEFAULT '{}',
    annotations JSONB NOT NULL DEFAULT '{}',
    starts_at TIMESTAMPTZ NOT NULL,
    ends_at TIMESTAMPTZ,
    UNIQUE (fingerprint, starts_at)
);
-- On its own, for a table from before there was one
ALTER TABLE handrail.alerts ADD COLUMN IF NOT EXISTS closed_at TIMESTAMPTZ;
CREATE INDEX IF NOT EXISTS alerts_starts_at ON handrail.alerts (starts_at);
