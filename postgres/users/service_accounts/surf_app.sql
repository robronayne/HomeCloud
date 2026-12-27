-- Create user if it doesn't exist (idempotent)
-- Password should be set via Ansible vault variable: {{ surf_app_password }}
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'surf_app') THEN
        CREATE USER surf_app WITH PASSWORD '{{ surf_app_password }}';
    END IF;
END
$$;

-- Grant roles (idempotent - GRANT is safe to run multiple times)
GRANT surf_read TO surf_app;
GRANT surf_write TO surf_app;

COMMENT ON ROLE surf_app IS 'Service account for surf app backend with read/write access';
