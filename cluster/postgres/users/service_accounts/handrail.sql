-- Created by the postgres Ansible role, with the password from Vaultwarden

CREATE USER handrail WITH LOGIN PASSWORD '{{ handrail_password | replace("'", "''") }}';
