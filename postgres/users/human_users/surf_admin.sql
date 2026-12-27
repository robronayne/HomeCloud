-- Create admin user if it doesn't exist (idempotent)
-- Password should be set via Ansible vault variable: {{ surf_admin_password }}
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'surf_admin') THEN
        CREATE USER surf_admin WITH PASSWORD '{{ surf_admin_password }}';
    END IF;
END
$$;

-- Grant superuser privileges on surf_app database
GRANT ALL PRIVILEGES ON DATABASE surf_app TO surf_admin;

-- Grant all privileges on schemas
GRANT ALL PRIVILEGES ON SCHEMA public TO surf_admin;
GRANT ALL PRIVILEGES ON SCHEMA auth TO surf_admin;

-- Grant all privileges on all tables
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO surf_admin;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA auth TO surf_admin;

-- Grant all privileges on all sequences
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO surf_admin;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA auth TO surf_admin;

-- Grant privileges on future objects
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL PRIVILEGES ON TABLES TO surf_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT ALL PRIVILEGES ON TABLES TO surf_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL PRIVILEGES ON SEQUENCES TO surf_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT ALL PRIVILEGES ON SEQUENCES TO surf_admin;

COMMENT ON ROLE surf_admin IS 'Human administrator account with full privileges on surf_app database';
