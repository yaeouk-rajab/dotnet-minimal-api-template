#!/usr/bin/env bash
# Runs a built API image in Production against a real MongoDB and checks that
# it is healthy, can query the database and shuts down cleanly.
#
# usage: smoke-test.sh <image>
#
# Starts its own MongoDB, so it needs only Docker, with ports 8080 and 27017
# free. Both containers are removed on exit, after the API's logs are printed.
set -euo pipefail

image="${1:?image to test}"

cleanup() {
  echo "--- application logs"
  docker logs projectname-smoke-api 2>&1 || true
  docker rm -fv projectname-smoke-api projectname-smoke-db >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker run -d --name projectname-smoke-db --network host \
  mirror.gcr.io/library/mongo:7.0 >/dev/null

docker run -d --name projectname-smoke-api --network host \
  -e ASPNETCORE_ENVIRONMENT=Production \
  -e Mongo__ConnectionString=mongodb://localhost:27017 \
  -e Mongo__DatabaseName=projectname_smoke \
  -e Jwt__Secret=ci-smoke-secret-not-for-production-0123456789 \
  "$image" >/dev/null

# /health pings MongoDB, so it only succeeds once both are up.
healthy=
for _ in $(seq 1 45); do
  if curl -fsS http://localhost:8080/health; then healthy=1; break; fi
  [ "$(docker inspect -f '{{.State.Running}}' projectname-smoke-api)" = true ] || break
  sleep 2
done
echo
if [ -z "$healthy" ]; then
  echo "::error::The API never reported healthy on /health"
  docker logs projectname-smoke-db 2>&1 | tail -20
  exit 1
fi

# An unknown user is looked up in the database and refused.
response=$(curl -sS -w ' %{http_code}' http://localhost:8080/api/auth/login \
  -H 'content-type: application/json' \
  -d '{"username":"smoke","password":"not-a-real-password"}')
echo "$response"
if [[ "$response" != *"Invalid username or password."*" 400" ]]; then
  echo "::error::The login endpoint did not refuse an unknown user"
  exit 1
fi

docker stop --time 20 projectname-smoke-api >/dev/null
exit_code=$(docker inspect -f '{{.State.ExitCode}}' projectname-smoke-api)
if [ "$exit_code" != 0 ]; then
  echo "::error::Container exited with code $exit_code on SIGTERM"
  exit 1
fi
