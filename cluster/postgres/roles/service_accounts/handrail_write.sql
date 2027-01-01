/*
 * Role: handrail_write
 *
 * Description:
 *   Lets Handrail read and add rows, and change those that are not over yet. It can
 *   delete nothing, and has no access to the other databases.
 */
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'handrail_write') THEN
        CREATE ROLE handrail_write;
    END IF;
END $$;

-- Without this, every user of the server could connect
REVOKE CONNECT ON DATABASE handrail FROM PUBLIC;
GRANT CONNECT ON DATABASE handrail TO handrail_write;
GRANT USAGE ON SCHEMA handrail TO handrail_write;
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA handrail TO handrail_write;
