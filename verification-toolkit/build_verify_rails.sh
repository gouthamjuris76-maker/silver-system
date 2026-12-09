#!/usr/bin/env bash
# =============================================================================
# Code Secure Escrow - Rails Build Verification runner          version 1.0
#
# Rebuilds a Ruby on Rails application from an escrow deposit ALONE and
# records PASS/FAIL for each step. Run it inside an environment with NO
# network access (e.g. `unshare -n`, `docker run --network none`, or an AWS
# build host in a private subnet without NAT). PostgreSQL and Redis are
# started locally inside the same isolated environment.
#
# Usage: build_verify_rails.sh <deposit_dir> <report_file>
# Needs: the Ruby version in .ruby-version, the Bundler version in
#        Gemfile.lock, PostgreSQL server binaries (PG_BIN), redis-server.
# =============================================================================
set -uo pipefail
DEP="$(cd "$1" && pwd)"; REPORT="$2"
PG_BIN="${PG_BIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | tail -1)}"
WORK="$(mktemp -d)"; chmod 755 "$WORK"
export HOME="$WORK/home" GEM_HOME="$WORK/gems" GEM_PATH="$WORK/gems:${BUILD_TOOLS_GEM_PATH:-}" \
       BUNDLE_APP_CONFIG="$WORK/bundle" PATH="$WORK/gems/bin:${BUILD_TOOLS_BIN:-}:$PATH" \
       RAILS_LOG_TO_STDOUT=0
mkdir -p "$HOME"
PASS=0; FAIL=0
log()  { printf '%s\n' "$*" | tee -a "$REPORT"; }
step() { # step "name" command...
  local name="$1"; shift; local t0=$SECONDS
  if "$@" >"$WORK/step.log" 2>&1; then
    log "  [PASS] $name ($((SECONDS-t0))s)"; PASS=$((PASS+1))
  else
    log "  [FAIL] $name ($((SECONDS-t0))s) - cause:"
    { grep -m3 -iE 'error|cannot|could not|denied|undefined|missing|not found|failed' "$WORK/step.log" || tail -4 "$WORK/step.log"; } \
      | cut -c1-200 | sed 's/^/           /' | tee -a "$REPORT"; FAIL=$((FAIL+1))
  fi
}

: > "$REPORT"
log "CODE SECURE ESCROW - BUILD VERIFICATION REPORT (Ruby on Rails) v1.0"
log "======================================================================"
log "Deposit          : $DEP"
log "Deposit content  : $(cd "$DEP" && find . -type f -not -path './.git/*' -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -c1-64)  (SHA-256 of file list)"
log "Started (UTC)    : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""
log "Environment"
if timeout 5 bash -c 'exec 3<>/dev/tcp/rubygems.org/443' 2>/dev/null; then
  log "  [WARN] network is reachable - this run is NOT an isolated build"
else
  log "  [OK]   no network access: build uses the deposit only"
fi
WANT_RUBY="$(cat "$DEP/.ruby-version" 2>/dev/null | sed 's/^ruby-//')"
HAVE_RUBY="$(ruby -e 'print RUBY_VERSION')"
WANT_BUNDLER="$(awk '/BUNDLED WITH/{getline; gsub(/ /,""); print}' "$DEP/Gemfile.lock")"
log "  Ruby required/used    : ${WANT_RUBY:-not declared} / $HAVE_RUBY"
log "  Bundler required      : ${WANT_BUNDLER:-not declared}"
log "  Gems in vendor/cache  : $(ls "$DEP/vendor/cache" 2>/dev/null | grep -c '\.gem$')"
log ""
log "Steps"
cp -a "$DEP" "$WORK/app"; cd "$WORK/app"
step "Ruby version matches .ruby-version" test "$WANT_RUBY" = "$HAVE_RUBY"
step "Bundler ${WANT_BUNDLER} installed from deposit/tooling" bash -c "gem install --local '$DEP'/vendor/cache/bundler-${WANT_BUNDLER}.gem --no-document 2>/dev/null || gem list -i bundler -v '${WANT_BUNDLER}'"
BUNDLE="bundle _${WANT_BUNDLER}_"
step "All gems install offline from vendor/cache (frozen lockfile)" bash -c "$BUNDLE config set --local deployment true && $BUNDLE config set --local path '$WORK/bundle-path' && $BUNDLE install --local"

# local PostgreSQL and Redis, inside the isolated environment
PGDATA="$WORK/pg"; PGSOCK="$WORK/pgsock"; mkdir -p "$PGSOCK"
RUNAS=""; [ "$(id -u)" = 0 ] && { id builder >/dev/null 2>&1 || useradd -M builder; chown -R builder "$WORK"; RUNAS="runuser -u builder --"; }
step "PostgreSQL started (local, no network)" bash -c "$RUNAS $PG_BIN/initdb -D '$PGDATA' -A trust -U postgres -E UTF8 --locale=C && $RUNAS $PG_BIN/pg_ctl -D '$PGDATA' -o '-k $PGSOCK -c listen_addresses=' -l '$WORK/pg.log' -w start"
step "Redis started (local)" bash -c "redis-server --port 6390 --bind 127.0.0.1 --daemonize yes --dir '$WORK'"
export DATABASE_URL="postgres://postgres@localhost/audit_build?host=$PGSOCK" REDIS_URL="redis://127.0.0.1:6390/0"
export SECRET_KEY_BASE_DUMMY=1
step "Database created and schema loaded" bash -c "RAILS_ENV=test $BUNDLE exec bin/rails db:create db:schema:load 2>&1 || RAILS_ENV=test $BUNDLE exec bin/rails db:create db:migrate"
step "All code files load (zeitwerk:check, production)" bash -c "RAILS_ENV=production $BUNDLE exec bin/rails zeitwerk:check"
step "Assets compile (assets:precompile, production)" bash -c "RAILS_ENV=production $BUNDLE exec bin/rails assets:precompile"
step "Sidekiq loads and connects to Redis" bash -c "RAILS_ENV=production $BUNDLE exec ruby -e 'require \"sidekiq\"; require \"./config/environment\"; Sidekiq.redis { |c| c.ping }; puts Sidekiq::VERSION'"
step "Application boots and serves /up (production)" bash -c "(RAILS_ENV=production SECRET_KEY_BASE=dummy $BUNDLE exec bin/rails server -b 127.0.0.1 -p 3999 >'$WORK/server.log' 2>&1 &) ; for i in \$(seq 1 40); do sleep 1; curl -fsS http://127.0.0.1:3999/up >/dev/null 2>&1 && exit 0; done; exit 1"
step "Vendor's automated test suite passes" bash -c "RAILS_ENV=test $BUNDLE exec bin/rails test"

pkill -f 'puma.*3999' 2>/dev/null; redis-cli -p 6390 shutdown nosave >/dev/null 2>&1
$RUNAS $PG_BIN/pg_ctl -D "$PGDATA" -m fast stop >/dev/null 2>&1
ASSETS="$(cd public/assets 2>/dev/null && find . -type f | wc -l)"
log ""
log "Built artefacts   : public/assets ($ASSETS files) - fingerprints kept for the production match"
(cd public/assets 2>/dev/null && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "${REPORT%.txt}-built-assets.sha256"
log "Finished (UTC)    : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "RESULT            : $([ $FAIL -eq 0 ] && echo "PASS ($PASS of $PASS steps)" || echo "FAIL ($FAIL of $((PASS+FAIL)) steps failed)")"
rm -rf "$WORK"
[ $FAIL -eq 0 ]
