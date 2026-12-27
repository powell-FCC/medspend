#!/usr/bin/env bash
# Runs tests/phase7g1-locations-integration.test.ts against a disposable local stack
# (Postgres + PostgREST) with every migration applied, including Phase 7G.1: the application's
# own server functions with real signed JWTs for an owner, an admin, staff, another
# organization's owner, a removed member, a non-member and anon.
#
# Nothing here reads .env files or talks to a hosted project. Containers listen on 127.0.0.1
# only and are removed when the script exits.
#
# Usage: supabase/tests/run_phase7g1_locations_integration.sh
# With MEDSPEND_7G1_INTEGRATION_REST_URL set to a running local PostgREST that already has the
# fixture, only the tests run.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
jwt_secret="local-test-only-jwt-secret-not-used-anywhere-else"
run_tests() {
  (cd "$root" && MEDSPEND_ITEST_REST_URL="$1" MEDSPEND_ITEST_JWT_SECRET="$jwt_secret" \
    node --test tests/phase7g1-locations-integration.test.ts)
  echo "run_phase7g1_locations_integration: passed"
}
if [ -n "${MEDSPEND_7G1_INTEGRATION_REST_URL:-}" ]; then
  run_tests "$MEDSPEND_7G1_INTEGRATION_REST_URL"
  exit 0
fi

db_container="medspend_7g1_integration_db_$$"
rest_container="medspend_7g1_integration_rest_$$"
db_port="${MEDSPEND_7G1_INTEGRATION_DB_PORT:-55611}"
rest_port="${MEDSPEND_7G1_INTEGRATION_REST_PORT:-55612}"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$db_port" PGOPTIONS="-c client_min_messages=warning"

cleanup() { docker rm -f "$rest_container" "$db_container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run -d --name "$db_container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$db_port:5432" -p "127.0.0.1:$rest_port:3000" \
  public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
# The image restarts Postgres once while it initializes: wait for several good answers in a row.
ready=0
for _ in $(seq 1 90); do
  if psql -X -At -U supabase_admin -d postgres -c "select 1 from pg_roles where rolname = 'authenticator'" 2>/dev/null | grep -q 1; then
    ready=$((ready + 1))
    [ "$ready" -ge 4 ] && break
  else
    ready=0
  fi
  sleep 1
done
psql -X -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f "$root/supabase/tests/integration/local_stack_setup.sql" >/dev/null
for migration in "$root"/supabase/migrations/*.sql; do
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$migration" >/dev/null
done
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$root/supabase/tests/integration/phase7g1_locations_fixture.sql" >/dev/null
docker run -d --name "$rest_container" --network "container:$db_container" \
  -e PGRST_DB_URI="postgres://authenticator:local-test-only@127.0.0.1:5432/postgres" \
  -e PGRST_DB_SCHEMAS=public -e PGRST_DB_ANON_ROLE=anon \
  -e PGRST_JWT_SECRET="$jwt_secret" -e PGRST_SERVER_PORT=3000 \
  public.ecr.aws/supabase/postgrest:v14.15 >/dev/null
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$rest_port/" >/dev/null 2>&1; then break; fi
  sleep 1
done
run_tests "http://127.0.0.1:$rest_port"
