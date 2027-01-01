-- Create database if it doesn't exist (idempotent)
SELECT 'CREATE DATABASE handrail'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'handrail')\gexec
