-- Create role if it doesn't exist (idempotent)
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'surf_write') THEN
        CREATE ROLE surf_write;
    END IF;
END
$$;

-- Grant CONNECT privilege to the role on the database
GRANT CONNECT ON DATABASE surf_app TO surf_write;

-- Grant USAGE on schemas
GRANT USAGE ON SCHEMA public TO surf_write;
GRANT USAGE ON SCHEMA auth TO surf_write;

-- Grant full CRUD on all tables in public schema
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO surf_write;

-- Grant full CRUD on all tables in auth schema
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA auth TO surf_write;

-- Grant usage on sequences (for auto-increment/serial columns)
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO surf_write;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA auth TO surf_write;

-- Grant permissions on future tables
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO surf_write;
ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO surf_write;

-- Grant permissions on future sequences
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO surf_write;
ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT USAGE, SELECT ON SEQUENCES TO surf_write;

-- Ensure role is inheritable
ALTER ROLE surf_write INHERIT;

COMMENT ON ROLE surf_write IS 'Read/write access to surf_app database for service accounts';
