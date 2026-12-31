#!/usr/bin/env bash
#
# Build and install pg_tle from source at a given tag, preload it, and restart
# PostgreSQL, so the pg_tle tests can run against an old release.
#
# Usage: bin/build-pgtle.sh <tag> [src-dir]
#   tag      a tag of https://github.com/aws/pg_tle, e.g. v1.3.4
#   src-dir  clone destination (default: a new mktemp directory)
#
# Needs: git, make, a C compiler, pg_config for the target server, and a
# running local server reachable by psql. Run as root or with passwordless sudo.
# Installs into the server's real extension directory, so use a throwaway
# server or container.
#
# Exit codes: 1 usage; 2 clone/checkout failed; 3 build or install failed;
# 4 postgresql.conf could not be edited; 5 restart failed; 6 pg_tle not usable
# after restart.

set -euo pipefail

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "Usage: $0 <tag> [src-dir]" >&2; exit 1; }
tag=$1
case $tag in
  v[0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "Tag must look like v1.3.4: $tag" >&2; exit 1 ;;
esac
src=${2:-$(mktemp -d)}

sudo_cmd=
[ "$(id -u)" -eq 0 ] || sudo_cmd=sudo

# Build dependencies (flex for the GUC parser, krb5 headers for PostgreSQL's pgxs)
if command -v apt-get >/dev/null 2>&1; then
  $sudo_cmd apt-get update -qq && $sudo_cmd apt-get install -y -qq flex libkrb5-dev \
    || { echo "installing build dependencies failed" >&2; exit 3; }
fi

git clone --quiet https://github.com/aws/pg_tle "$src/pg_tle" \
  || { echo "clone failed" >&2; exit 2; }
git -C "$src/pg_tle" checkout --quiet "$tag" \
  || { echo "checkout of $tag failed" >&2; exit 2; }

# Older tags may not build with a newer server's headers; a failure here is
# reported as-is rather than patched around.
make -C "$src/pg_tle" -j"$(nproc)" || { echo "build of $tag failed" >&2; exit 3; }
$sudo_cmd make -C "$src/pg_tle" install || { echo "install of $tag failed" >&2; exit 3; }

# Only the last shared_preload_libraries line takes effect, so edit the
# existing one rather than appending a second.
conf=$(psql -X -tAc "SHOW config_file") || { echo "cannot reach server" >&2; exit 4; }
current=$(psql -X -tAc "SHOW shared_preload_libraries") || exit 4
case ",$current," in
  *,pg_tle,*) ;;
  *)
    new=${current:+$current,}pg_tle
    $sudo_cmd python3 -I - "$conf" "$new" <<'PY' || { echo "cannot edit $conf" >&2; exit 4; }
import re, sys
path, new = sys.argv[1], sys.argv[2]
text = open(path).read()
line = "shared_preload_libraries = '%s'" % new
pat = re.compile(r"^\s*shared_preload_libraries\s*=.*$", re.M)
text = pat.sub(line, text) if pat.search(text) else text + "\n" + line + "\n"
open(path, "w").write(text)
PY
    ;;
esac

data=$(psql -X -tAc "SHOW data_directory") || exit 5
if command -v pg_ctlcluster >/dev/null 2>&1 && [ -n "${PGCLUSTER:-}" ]; then
  $sudo_cmd pg_ctlcluster "${PGCLUSTER%%/*}" "${PGCLUSTER#*/}" restart || { echo "restart failed" >&2; exit 5; }
else
  pg_ctl=$(pg_config --bindir)/pg_ctl
  if [ "$(id -u)" -eq 0 ]; then
    su postgres -c "'$pg_ctl' -D '$data' -w restart"
  else
    "$pg_ctl" -D "$data" -w restart
  fi || { echo "restart failed" >&2; exit 5; }
fi

psql -X -c "CREATE EXTENSION IF NOT EXISTS pg_tle" >/dev/null \
  || { echo "pg_tle not usable after restart" >&2; exit 6; }
echo "pg_tle $(psql -X -tAc "SELECT extversion FROM pg_extension WHERE extname='pg_tle'") installed from $tag"
