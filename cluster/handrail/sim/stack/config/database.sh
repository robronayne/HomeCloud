#!/bin/sh
# Makes the database as the postgres Ansible role does, from the same files. See integration in ../../../bin/test
set -eu
folder=/repo/cluster/postgres
sql() { psql -q -U postgres -v ON_ERROR_STOP=1 "$@"; }
sql < $folder/databases/handrail/database.sql
for file in schemas/handrail tables/handrail.alerts tables/handrail.commands; do
  sql -d handrail < "$folder/databases/handrail/$file.sql"
done
sed "s/{{.*}}/$POSTGRES_PASSWORD/" $folder/users/service_accounts/handrail.sql | sql
{ cat $folder/roles/service_accounts/handrail_write.sql; echo "GRANT handrail_write TO handrail;"; } | sql -d handrail
