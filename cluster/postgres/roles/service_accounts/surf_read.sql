-- Create role if it doesn't exist (idempotent)
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'surf_read') THEN
        CREATE ROLE surf_read;
    END IF;
END
$$;

-- Grant CONNECT privilege to the role on the database
GRANT CONNECT ON DATABASE surf_app TO surf_read;

-- Grant USAGE on schemas
GRANT USAGE ON SCHEMA public TO surf_read;
GRANT USAGE ON SCHEMA auth TO surf_read;

-- Grant SELECT on all tables in public schema
GRANT SELECT ON ALL TABLES IN SCHEMA public TO surf_read;

-- Grant SELECT on all tables in auth schema
GRANT SELECT ON ALL TABLES IN SCHEMA auth TO surf_read;

-- Grant SELECT on future tables
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO surf_read;
ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT SELECT ON TABLES TO surf_read;

-- Ensure role is inheritable
ALTER ROLE surf_read INHERIT;

-- Grant read access to surf_analytics database schemas
-- This allows the surf app to query live swell/wind data
GRANT CONNECT ON DATABASE surf_analytics TO surf_read;
GRANT USAGE ON SCHEMA reference TO surf_read;
GRANT USAGE ON SCHEMA ingested TO surf_read;
GRANT SELECT ON ALL TABLES IN SCHEMA reference TO surf_read;
GRANT SELECT ON ALL TABLES IN SCHEMA ingested TO surf_read;
ALTER DEFAULT PRIVILEGES IN SCHEMA reference GRANT SELECT ON TABLES TO surf_read;
ALTER DEFAULT PRIVILEGES IN SCHEMA ingested GRANT SELECT ON TABLES TO surf_read;

COMMENT ON ROLE surf_read IS 'Read-only access to surf_app and surf_analytics databases for service accounts';
