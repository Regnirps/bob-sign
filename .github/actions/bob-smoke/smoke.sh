#!/usr/bin/env bash
# Smoke test for a BOB image (called by action.yml in this folder).
# Env: SMOKE_IMAGE, OFFICIAL_IMAGE, POSTGRES_IMAGE. Reads .version and lib/bob_brand.rb
# from the checked-out commit. Every check fails hard.
set -euo pipefail

: "${SMOKE_IMAGE:?}" "${OFFICIAL_IMAGE:?}" "${POSTGRES_IMAGE:?}"

work="$RUNNER_TEMP/bob-smoke"
mkdir -p "$work"
app=bob-smoke
db=bob-smoke-db
net=bob-smoke

cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "Smoke test failed. Error lines from the app container:"
    docker logs "$app" > "$work/app-fail.log" 2>&1 || true
    grep -iE 'error|exception|fatal|fail' "$work/app-fail.log" | tail -n 200 || true
  fi
  docker rm -f "$app" "$db" > /dev/null 2>&1 || true
  docker network rm "$net" > /dev/null 2>&1 || true
  exit "$rc"
}
trap cleanup EXIT

fail() {
  echo "::error::$1"
  exit 1
}

# Throwaway values made here; not repo secrets, gone after the job.
SECRET_KEY_BASE="$(openssl rand -hex 64)"
echo "::add-mask::$SECRET_KEY_BASE"
PGPW="$(openssl rand -hex 16)"
echo "::add-mask::$PGPW"
# The app's own redis password, derived as in config/dotenv.rb and
# lib/puma/plugin/redis_server.rb: SHA1("redis" + SECRET_KEY_BASE).
REDISCLI_AUTH="$(printf 'redis%s' "$SECRET_KEY_BASE" | sha1sum | cut -d' ' -f1)"
echo "::add-mask::$REDISCLI_AUTH"
export SECRET_KEY_BASE REDISCLI_AUTH

# A throwaway Postgres, like production. DocuSeal 3.4.0 (the official image too)
# does not boot on SQLite: NoMethodError has_many_inversing=.
docker network create "$net" > /dev/null
docker run -d --name "$db" --network "$net" \
  -e POSTGRES_PASSWORD="$PGPW" -e POSTGRES_DB=docuseal "$POSTGRES_IMAGE" > /dev/null
deadline=$((SECONDS + 60))
until docker exec "$db" pg_isready -q -U postgres -d docuseal; do
  if (( SECONDS >= deadline )); then break; fi
  sleep 2
done
docker exec "$db" pg_isready -q -U postgres -d docuseal || fail "Postgres did not start"
DATABASE_URL="postgresql://postgres:$PGPW@$db:5432/docuseal"
export DATABASE_URL

# No SMTP variables.
docker run -d --name "$app" --network "$net" -p 127.0.0.1:3000:3000 \
  -e DATABASE_URL -e SECRET_KEY_BASE "$SMOKE_IMAGE" > /dev/null

running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$app" 2> /dev/null)" = "true" ]
}

# 1. /up: retry for up to 180 s, then one final hard check.
deadline=$((SECONDS + 180))
until curl -fsS -o /dev/null http://localhost:3000/up; do
  if (( SECONDS >= deadline )); then break; fi
  running || fail "Container stopped before /up answered"
  sleep 3
done
curl -fsS -o /dev/null http://localhost:3000/up
up_at=$SECONDS
echo "/up OK"

# 2. Embedded Redis answers on the app's port with the app's password.
deadline=$((SECONDS + 30))
until [ "$(docker exec -e REDISCLI_AUTH "$app" redis-cli --no-auth-warning -p 16379 ping 2> /dev/null)" = "PONG" ]; do
  if (( SECONDS >= deadline )); then break; fi
  sleep 2
done
pong="$(docker exec -e REDISCLI_AUTH "$app" redis-cli --no-auth-warning -p 16379 ping)"
[ "$pong" = "PONG" ] || fail "Embedded redis did not answer PONG"
echo "Embedded redis: PONG"

# 3. Embedded Sidekiq is running. Its launcher logs nothing at INFO when started
#    this way, so the proof is its heartbeat: it adds itself to the "processes"
#    set in redis every few seconds once Sidekiq::Launcher#run has started.
deadline=$((SECONDS + 60))
procs=0
while (( SECONDS < deadline )); do
  procs="$(docker exec -e REDISCLI_AUTH "$app" redis-cli --no-auth-warning -p 16379 scard processes 2> /dev/null || echo 0)"
  if [[ "$procs" =~ ^[0-9]+$ ]] && (( procs >= 1 )); then break; fi
  running || fail "Container stopped while waiting for Sidekiq"
  sleep 2
done
[[ "$procs" =~ ^[0-9]+$ ]] && (( procs >= 1 )) || fail "Embedded Sidekiq never sent a heartbeat to redis"
echo "Embedded Sidekiq: heartbeat seen ($procs process)"

# 4. Still running more than 10 s after /up (puma stops itself if redis dies),
#    and no redis connection failure in the log.
if (( SECONDS - up_at < 12 )); then sleep $((12 - (SECONDS - up_at))); fi
running || fail "Container stopped after /up"
docker logs "$app" > "$work/app.log" 2>&1
if grep -q 'Unable to connect to redis' "$work/app.log"; then
  fail "App log says: Unable to connect to redis"
fi
echo "Container still running $((SECONDS - up_at)) s after /up"

# 5. Page title; newlines go first because <title> spans several lines.
#    The image carries the BOB Pro branding, so the signed-out title must say BOB Pro.
want='BOB Pro'
curl -fsS -o "$work/setup.html" http://localhost:3000/setup
tr -d '\n' < "$work/setup.html" > "$work/setup.flat"
grep -q "<title>[^<]*$want" "$work/setup.flat" || fail "/setup title does not contain '$want'"
echo "/setup title contains '$want'"

# 6. /version equals .version.
curl -fsS -o "$work/version.txt" http://localhost:3000/version
if ! grep -qxF "$(cat .version)" "$work/version.txt"; then
  fail "/version is '$(head -c 100 "$work/version.txt")', expected '$(cat .version)'"
fi
echo "/version OK: $(cat .version)"

# 7. Redis major.minor must match the official image (same dump.rdb format).
ours_out="$(docker run --rm --entrypoint redis-server "$SMOKE_IMAGE" --version)"
official_out="$(docker run --rm --entrypoint redis-server "$OFFICIAL_IMAGE" --version)"
ours="$(sed -n 's/.* v=\([0-9][0-9.]*\) .*/\1/p' <<< "$ours_out")"
official="$(sed -n 's/.* v=\([0-9][0-9.]*\) .*/\1/p' <<< "$official_out")"
{
  echo "### Smoke test: \`$SMOKE_IMAGE\`"
  echo "- Version: \`$(cat .version)\`"
  echo "- Title check: \`$want\`"
  echo "- Embedded redis PONG, Sidekiq heartbeat, running after /up: yes"
  echo "- Redis in this image: \`${ours:-unknown}\`"
  echo "- Redis in the official 3.4.0 image: \`${official:-unknown}\`"
} >> "$GITHUB_STEP_SUMMARY"
echo "Redis: ours=${ours:-unknown} official=${official:-unknown}"
[ -n "$ours" ] && [ -n "$official" ] || fail "Could not read a redis version"
if [ "$(cut -d. -f1,2 <<< "$ours")" != "$(cut -d. -f1,2 <<< "$official")" ]; then
  fail "Redis major.minor differs: ours $ours, official $official"
fi

# 8. The monthly copy (lib/bob_backup.rb), with this image's own pg_dump and age: make one
#    into a folder, open it with a throwaway key, restore it and compare it with the
#    original. backup_check.rb must also refuse a copy that is cut short.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
in_app() { docker exec -w /app "$@"; }
in_app "$app" mkdir -m 777 /tmp/bob-backup # The app gives up root when it starts.
docker cp -q "$here/backup_make.rb" "$app:/tmp/bob-backup/make.rb"
docker cp -q "$here/backup_check.rb" "$app:/tmp/bob-backup/check.rb"
in_app "$app" age-keygen -o /tmp/bob-backup/key 2> /dev/null
recipient="$(in_app "$app" age-keygen -y /tmp/bob-backup/key)"
in_app -e BOB_BACKUP_BUCKET=none -e BOB_BACKUP_REGION=none -e BOB_BACKUP_ACCESS_KEY_ID=none \
  -e BOB_BACKUP_SECRET_ACCESS_KEY=none -e BOB_BACKUP_RECIPIENT="$recipient" \
  "$app" bundle exec rails runner /tmp/bob-backup/make.rb /tmp/bob-backup/copy > "$work/backup-make.log" 2>&1 \
  || { grep -v '^[[:space:]]*from ' "$work/backup-make.log" | tail -n 20; fail "No copy could be made"; }
grep '^Copy made' "$work/backup-make.log" || fail "No copy was made"

check_copy() {
  in_app "$app" ruby /tmp/bob-backup/check.rb "$1" /tmp/bob-backup/key /data/docuseal/attachments
}
check_copy /tmp/bob-backup/copy || fail "The copy does not match the original"

for name in database.dump files.tar manifest.json; do
  in_app "$app" sh -c "rm -rf /tmp/bob-backup/cut && cp -r /tmp/bob-backup/copy /tmp/bob-backup/cut && \
    truncate -s \$((\$(stat -c %s /tmp/bob-backup/copy/$name.age) - 100)) /tmp/bob-backup/cut/$name.age"
  if out="$(check_copy /tmp/bob-backup/cut 2>&1)"; then fail "A $name.age cut short passed the check"; fi
  grep -qxF "CHECK FAILED: $name.age cannot be opened" <<< "$out" || fail "A $name.age cut short failed for another reason: $out"
done
echo "Copy cut short: refused, for each of its three files"
echo "- Monthly copy: made, opened, restored and compared; refused when cut short" >> "$GITHUB_STEP_SUMMARY"

echo "Smoke test passed"
