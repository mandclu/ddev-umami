#!/usr/bin/env bats

# Automated tests for ddev-umami.
#
# Run locally (skipping the GitHub release test):
#   bats tests/test.bats --filter-tags '!release'

setup() {
  set -eu -o pipefail

  export GITHUB_REPO="mandclu/ddev-umami"
  export PROJNAME="test-umami"
  export TESTDIR="${HOME}/tmp/bats-ddev/${PROJNAME}"
  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"

  mkdir -p "${TESTDIR}"
  cd "${TESTDIR}"
  ddev config --project-type=php --project-name="${PROJNAME}"
  ddev start -y
}

teardown() {
  cd "${TESTDIR}" || true
  ddev delete -Oy || true
  rm -rf "${TESTDIR}"
}

assert_services_healthy() {
  for svc in umami umami-db; do
    local container="ddev-${PROJNAME}-${svc}"
    run docker inspect -f '{{.State.Running}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${container}"
    [ "$status" -eq 0 ]
    [[ "$output" == "true healthy" ]]
  done
}

assert_umami_endpoints() {
  # Custom tracker script reachable internally from web container
  run ddev exec "curl -sf -o /dev/null -w '%{http_code}' http://umami:3000/insights.js"
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]

  # Custom tracker script reachable externally via DDEV Traefik router
  run curl -sfk -o /dev/null -w '%{http_code}' "https://${PROJNAME}.ddev.site:3002/insights.js"
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]

  # Custom collect endpoint rewrites to /api/send (empty JSON triggers 400 validation)
  run ddev exec "curl -s -o /dev/null -w '%{http_code}' -X POST http://umami:3000/telemetry/send -H 'Content-Type: application/json' -d '{}'"
  [ "$status" -eq 0 ]
  [ "$output" = "400" ]

  # PostgreSQL readiness & reachability from web
  run docker exec "ddev-${PROJNAME}-umami-db" pg_isready -U umami -d umami
  [ "$status" -eq 0 ]
  run ddev exec "timeout 5 bash -c '</dev/tcp/umami-db/5432'"
  [ "$status" -eq 0 ]
}

@test "install from directory, verify services, and remove cleanly" {
  set -eu -o pipefail
  echo "# ddev add-on get ${DIR} for project ${PROJNAME}" >&3

  run ddev add-on get "${DIR}"
  [ "$status" -eq 0 ]

  [ -f .ddev/docker-compose.umami.yaml ]
  [ -f .ddev/commands/host/umami ]
  [ -f .ddev/.env.umami ]

  # Verify random APP_SECRET and ad-blocker-safe defaults were initialized
  local secret_1
  secret_1="$(grep '^APP_SECRET=' .ddev/.env.umami | cut -d= -f2-)"
  [ -n "${secret_1}" ]
  [ "$(grep '^TRACKER_SCRIPT_NAME=' .ddev/.env.umami | cut -d= -f2-)" = "insights.js" ]
  [ "$(grep '^COLLECT_API_ENDPOINT=' .ddev/.env.umami | cut -d= -f2-)" = "/telemetry/send" ]

  # Re-installing should preserve existing APP_SECRET
  run ddev add-on get "${DIR}"
  [ "$status" -eq 0 ]
  [ "$(grep '^APP_SECRET=' .ddev/.env.umami | cut -d= -f2-)" = "${secret_1}" ]

  run ddev restart -y
  [ "$status" -eq 0 ]

  assert_services_healthy
  assert_umami_endpoints

  # Clean removal
  run ddev add-on remove umami
  [ "$status" -eq 0 ]
  [ ! -e .ddev/docker-compose.umami.yaml ]
  [ ! -e .ddev/commands/host/umami ]
  [ ! -e .ddev/.env.umami ]
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} for project ${PROJNAME}" >&3

  run ddev add-on get "${GITHUB_REPO}"
  [ "$status" -eq 0 ]

  run ddev restart -y
  [ "$status" -eq 0 ]

  assert_services_healthy
  assert_umami_endpoints
}
