#!/bin/bash -eu
set -o pipefail
shopt -s inherit_errexit

log() { echo >&2 "[$(basename "$0")] $*"; }

tmp="$(mktemp)"

check_path() {
  local retries="$1"
  local requestPath="$2"
  local expected="$3"

  for (( i=0; ; ++i )); do
    log "Checking response from $requestPath ..."
    echo -e "GET $requestPath HTTP/1.0\r\nHost: local\r\n\r\n" |
        docker compose exec --no-TTY nginx \
            openssl s_client -quiet -connect 127.0.0.1:443 \
            >"$tmp" 2>&1 || true
    if grep --silent --fixed-strings "$expected" "$tmp"; then
      log "  Request responded correctly."
      return
    fi

    if [[ "$i" -lt "$retries" ]]; then
      log "  Request did not respond correctly; sleeping..."
      sleep 1
    else
      log "!!! Retry count exceeded."
      log "!!! Final response:"
      echo
      cat "$tmp"
      echo

      exit 1
    fi
  done
}

echo 'SSL_TYPE=selfsign
DOMAIN=local
SYSADMIN_EMAIL=no-reply@getodk.org' > .env

touch ./files/allow-postgres14-upgrade

crontab="./files/service/crontab"
crontabBackup="$(mktemp)"
revert_crontab() {
  if [[ -f "$crontabBackup" ]]; then
    mv "$crontabBackup" "$crontab"
  fi
}
trap revert_crontab EXIT
log "Injecting test cronjob..."
mv "$crontab" "$crontabBackup"
awk \
    -v bashScript="echo \"helo:stdout\"; echo >&2 \"helo:stderr\"" \
    -f /dev/stdin \
    "$crontabBackup" \
    >"$crontab" \
    <<'EOF'
      # copy config from the first job definition found, and replace:
      #
      # 1. the schedule with "every minute", and
      # 2. the final command with some logging
      #
      # This should test:
      #
      # 1. the user configured to execute jobs
      # 2. cron-exec & cron-environ
      # 3. that logging reaches the service docker container's logs

      # Inject the test job by copying the config of the first job
      # definition found.
      !testJobPrinted &&
          NF > 6 &&
          $0 !~ /^[[:space:]]*($|#|[^[:space:]]+=)/ {
        printf("* * * * * ");
        for(i=6; i<NF; ++i) printf("%s ", $i);

        printf("/usr/bin/bash -c '%s'\n", bashScript);
        testJobPrinted = 1
      }

      # Print every line in the original file.
      {
        print;
      }
EOF

log "Building docker containers (FRONTEND_BUILD_MODE='${FRONTEND_BUILD_MODE-}')..."
docker compose build --build-arg "FRONTEND_BUILD_MODE=$FRONTEND_BUILD_MODE"

log "Starting containers..."
docker compose up --detach

log "Verifying version.txt..."
case "$FRONTEND_BUILD_MODE" in
  source)     expectedClientHash="$(   cd client && git rev-parse HEAD)"
              expectedClientVersion="$(cd client && git describe --tags --always)"
              ;;
  fetch|test) expectedClientHash="0000000000000000000000000000000000000000"
              expectedClientVersion="$FRONTEND_VERSION"
              ;;
  *) exit 1
esac
diff \
     <(docker compose exec nginx cat /usr/share/nginx/html/version.txt) \
     <(cat <<EOF
versions:
$(git rev-parse HEAD) ($(git describe --tags --always))
 $expectedClientHash client ($expectedClientVersion)
 $(cd server && git rev-parse HEAD) server ($(cd server && git describe --tags --always))
EOF
     )
log "version.txt looks OK."

log "Verifying frontend..."
check_path 180 / 'ODK Central'
log "  Frontend started OK."

log "Verifying backend..."
check_path 20 /v1/projects '{"message":"Could not authenticate with the provided credentials.","code":401.2}'
log "  Backend started OK."

log "Verifying enketo..."
check_path 2 /-/ 'Enketo is running!'
log "  Enketo started OK."

log "Verifying pm2..."
docker compose exec service npx --no pm2 list | tee "$tmp"
processCount="$(grep --count online "$tmp")"
if [[ "$processCount" != 4 ]]; then
  log "!!! PM2 returned an unexpected count for online processes."
  log "!!!"
  log "!!! Expected 4, but got $processCount."

  exit 1
fi

log "Verifying cron environ (individual env vars)..."
if diff \
     <(docker compose exec service bash -c 'echo "$PGAPPNAME, $SENTRY_ORG_SUBDOMAIN"') \
     <(echo 'odkcentral, o130137')
then
  log "  cron vars working OK."
else
  log "!!! Test failed; see above for differences between '< actual' and '> expected'"
  exit 1
fi

log "Verifying full cron environ..."
if diff \
     <(
       docker compose exec service \
           env --ignore-environment \
               /usr/odk/cron-exec.pl /dev/shm/cron-environ env \
       | sort \
       | sed -E \
             -e 's/^SENTRY_TAGS=\{ "version.central": ".*/SENTRY_TAGS={ liable to change frequently }/' \
             -e 's/^SENTRY_RELEASE=v2.*/SENTRY_RELEASE=last_version/'
     ) \
     <(cat <<EOF
PGAPPNAME=odkcentral
PGDATABASE=odk
PGHOST=postgres14
PGPASSWORD=odk
PGUSER=odk
SENTRY_KEY=3cf75f54983e473da6bd07daddf0d2ee
SENTRY_ORG_SUBDOMAIN=o130137
SENTRY_PROJECT=1298632
SENTRY_RELEASE=last_version
SENTRY_TAGS={ liable to change frequently }
SENTRY_TRACE_RATE=0.1
EOF
    )
then
  log "  cron environment generated OK."
else
  log "!!! Test failed; see above for differences between '< actual' and '> expected'"
  exit 1
fi

log "Waiting for cron logging in docker container logs (this may take a minute)..."
deadline="$((SECONDS + 75))" # job repeats every 1 minute; 15 second buffer added
serviceContainerId="$(docker compose ps --quiet service)"
while true; do
  if  docker logs "$serviceContainerId"     2>/dev/null | grep >/dev/null helo:stdout &&
      docker logs "$serviceContainerId" 2>&1 >/dev/null | grep >/dev/null helo:stderr; then
    printf "\n"
    log "  Expected cron output found in container logs."
    break
  elif (( SECONDS > deadline )); then
    log "!!! Expected cron output not found in service container logs."
    exit 1
  else
    printf "."
    sleep 1
  fi
done

log "All OK."
