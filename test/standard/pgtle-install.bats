#!/usr/bin/env bats

# Test: pg_tle installation and functionality
#
# Tests that pg_tle registration SQL files can be installed and that
# extensions work correctly after installation:
# - make check-pgtle reports version
# - pg_tle extension can be created/updated
# - make run-pgtle installs registration
# - CREATE EXTENSION works after registration (tested in SQL)
# - Extension functions work correctly (tested in SQL)
# - Extension upgrades work (tested in SQL)
#
# This is an independent test that requires PostgreSQL and pg_tle

load ../lib/helpers

setup_file() {
  debug 1 ">>> ENTER setup_file: test-pgtle-install (PID=$$)"
  setup_topdir

  load_test_env "pgtle-install"
  ensure_foundation "$TEST_DIR"
  debug 1 "<<< EXIT setup_file: test-pgtle-install (PID=$$)"
}

setup() {
  load_test_env "pgtle-install"
  cd "$TEST_REPO"

  # Skip if PostgreSQL not available
  skip_if_no_postgres

  # Skip if pg_tle not available
  skip_if_no_pgtle

  # If PGTLE_TARGET_VERSION is set, ensure we're at that version
  # This allows multi-version testing without code duplication
  if [ -n "${PGTLE_TARGET_VERSION:-}" ]; then
    reset_pgtle_cache
    if ! ensure_pgtle_extension "$PGTLE_TARGET_VERSION"; then
      skip "Cannot install pg_tle $PGTLE_TARGET_VERSION: $PGTLE_EXTENSION_ERROR"
    fi
  fi
}

@test "pgtle-install: make check-pgtle reports pg_tle version" {
  # Ensure pg_tle extension is created first (required for check-pgtle)
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi
  
  run make check-pgtle
  assert_success
  # Should output version information
  assert_contains "$output" "pg_tle extension version:"
}

@test "pgtle-install: pg_tle is available and pgtle_admin role exists" {
  # Verify pg_tle is available in cluster
  run psql -X -tAc "SELECT EXISTS(SELECT 1 FROM pg_available_extensions WHERE name = 'pg_tle');"
  assert_success
  assert_contains "$output" "t"
  
  # Verify pgtle_admin role exists (may not exist until CREATE EXTENSION pg_tle is run)
  run psql -X -tAc "SELECT EXISTS(SELECT 1 FROM pg_roles WHERE rolname = 'pgtle_admin');"
  assert_success
  # Role may not exist yet, that's OK
  
  # Create or update pg_tle extension to newest version
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi
  
  # Verify we're using the newest version available
  local current_version
  current_version=$(psql -X -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_tle';" | tr -d '[:space:]')
  local newest_version
  newest_version=$(psql -X -tAc "SELECT MAX(version) FROM pg_available_extension_versions WHERE name = 'pg_tle';" | tr -d '[:space:]')
  [ "$current_version" = "$newest_version" ]
}

@test "pgtle-install: make run-pgtle installs extension registration" {
  # Ensure pg_tle extension is created (creates pgtle_admin role)
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi

  # Clean up any existing extension registration from previous test runs
  psql -X -c "DROP EXTENSION IF EXISTS \"pgxntool-test\";" >/dev/null 2>&1
  # Unregister from pg_tle if registered (only if pg_tle extension exists)
  psql -X -c "DO \$\$ BEGIN IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_tle') THEN PERFORM pgtle.uninstall_extension('pgxntool-test'); END IF; EXCEPTION WHEN no_data_found THEN NULL; END \$\$;" >/dev/null 2>&1

  # Remove physical extension files if installed (pg_tle refuses to register
  # extensions that have physical control files in the extension directory)
  local ext_dir
  ext_dir=$(psql -X -tAc "SELECT setting || '/extension' FROM pg_config WHERE name = 'SHAREDIR';" | tr -d '[:space:]')
  if [ -n "$ext_dir" ] && [ -f "$ext_dir/pgxntool-test.control" ]; then
    rm -f "$ext_dir"/pgxntool-test*
  fi

  # Generate pg_tle SQL files first
  run make pgtle
  assert_success

  # Run run-pgtle (this will install the registration SQL)
  run make run-pgtle
  if [ "$status" -ne 0 ]; then
    echo "make run-pgtle failed with status $status" >&2
    echo "Output:" >&2
    echo "$output" >&2
  fi
  assert_success
}

@test "pgtle-install: SQL tests (registration, functions, upgrades)" {
  # Ensure pg_tle extension is created
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi

  # Run the SQL test file which contains all pgTap tests
  # pgTap produces TAP output which we capture and pass through
  local sql_file="${BATS_TEST_DIRNAME}/pgtle-install.sql"
  run psql -X -v ON_ERROR_STOP=1 -f "$sql_file" 2>&1
  if [ "$status" -ne 0 ]; then
    echo "psql command failed with exit status $status" >&2
    echo "SQL file: $sql_file" >&2
    echo "Output:" >&2
    echo "$output" >&2
  fi
  assert_success
  
  # pgTap output should contain test results
  # We check for the plan line to ensure tests ran
  assert_contains "$output" "1.."
  if [[ "$output" == *"not ok"* ]]; then
    echo "$output" >&2
    return 1
  fi
}

@test "pgtle-install: empty upgrade file installs successfully" {
  # Empty upgrade files are intentional no-op upgrades (version bump only).
  # pg_tle should accept the generated SQL with empty upgrade content.

  # Clean up any existing registration and generated files
  psql -X -c "DROP EXTENSION IF EXISTS \"pgxntool-test\";" >/dev/null 2>&1
  # Unregister from pg_tle if registered (ignore error if not registered)
  psql -X -c "DO \$\$ BEGIN IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_tle') THEN PERFORM pgtle.uninstall_extension('pgxntool-test'); END IF; EXCEPTION WHEN no_data_found THEN NULL; END \$\$;" >/dev/null 2>&1
  rm -rf "$TEST_REPO/pg_tle"

  # Remove physical extension files if installed (pg_tle refuses to register
  # extensions that have physical control files in the extension directory)
  local ext_dir
  ext_dir=$(psql -X -tAc "SELECT setting || '/extension' FROM pg_config WHERE name = 'SHAREDIR';" | tr -d '[:space:]')
  if [ -n "$ext_dir" ] && [ -f "$ext_dir/pgxntool-test.control" ]; then
    rm -f "$ext_dir"/pgxntool-test*
  fi

  # Ensure pg_tle extension is installed in PostgreSQL (required for run-pgtle)
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi

  # Create an empty upgrade file (no-op upgrade from 0.1.1 to 0.1.2)
  touch "$TEST_REPO/sql/pgxntool-test--0.1.1--0.1.2.sql"

  # Generate and install pg_tle SQL (fresh generation)
  run make pgtle
  assert_success

  run make run-pgtle
  if [ "$status" -ne 0 ]; then
    echo "make run-pgtle failed with empty upgrade file" >&2
    echo "Output:" >&2
    echo "$output" >&2
  fi
  assert_success

  # Verify the upgrade path works
  run psql -X -v ON_ERROR_STOP=1 -c "
    CREATE EXTENSION \"pgxntool-test\" VERSION '0.1.1';
    ALTER EXTENSION \"pgxntool-test\" UPDATE TO '0.1.2';
    SELECT extversion FROM pg_extension WHERE extname = 'pgxntool-test';
  "
  assert_success
  assert_contains "$output" "0.1.2"

  # Cleanup
  rm -f "$TEST_REPO/sql/pgxntool-test--0.1.1--0.1.2.sql"
  psql -X -c "DROP EXTENSION IF EXISTS \"pgxntool-test\";" >/dev/null 2>&1 || true
}

# Helpers for the re-registration tests. Registrations live in the shared
# database and survive between runs, so those tests start with _rereg_start
# (unregister + save the files they edit) and teardown undoes it. The first
# test below uses _rereg_start too.
_rereg_unregister() {
  psql -X -v ON_ERROR_STOP=1 -c "DROP EXTENSION IF EXISTS \"pgxntool-test\";" >/dev/null
  psql -X -v ON_ERROR_STOP=1 -c "DO \$\$ BEGIN IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_tle') THEN PERFORM pgtle.uninstall_extension_if_exists('pgxntool-test'); END IF; END \$\$;" >/dev/null
}
_rereg_create_extension() {
  run psql -X -v ON_ERROR_STOP=1 -c "CREATE EXTENSION \"pgxntool-test\";"
  assert_success
}
_rereg_start() {
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi
  REREG_BACKUP="$BATS_TEST_TMPDIR/rereg-backup"
  mkdir -p "$REREG_BACKUP"
  cp -a "$TEST_REPO/sql" "$REREG_BACKUP/sql"
  cp -a "$TEST_REPO/pgxntool-test.control" "$REREG_BACKUP/"
  _rereg_unregister
}
_rereg_restore_files() {
  rm -rf "$TEST_REPO/sql" "$TEST_REPO/pg_tle"
  cp -a "$REREG_BACKUP/sql" "$TEST_REPO/sql"
  cp -a "$REREG_BACKUP/pgxntool-test.control" "$TEST_REPO/"
  # The restored control file is older than control.mk; make must rebuild it or it keeps the new default version
  rm -f "$TEST_REPO/control.mk"
}
teardown() {
  if [ -n "${REREG_BACKUP:-}" ]; then
    _rereg_unregister
    _rereg_restore_files
  fi
}
# 0 if the installed pg_tle is at least $1
_pgtle_at_least() {
  local ver
  ver=$(psql -X -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_tle';" | tr -d '[:space:]')
  [ "$(printf '%s\n%s\n' "$ver" "$1" | sort -V | head -1)" = "$1" ]
}

# Regenerate and register; $1 = "fail" to require failure (output kept in $output).
_rereg_register() {
  run make pgtle
  assert_success
  run make run-pgtle
  if [ "${1:-}" = fail ]; then
    assert_failure
  else
    assert_success
  fi
}
_rereg_set_control() {  # key value
  sed -i "s/^$1 = .*/$1 = '$2'/" "$TEST_REPO/pgxntool-test.control"
}
_rereg_script_text() {  # script name -> registered SQL text
  psql -X -tAc "SELECT pgtle.\"$1\"();"
}

# Registers and creates the extension at 0.1.0, the way a user would: 0.1.0 is
# the default when it is registered and created. Then 0.1.1 becomes the default
# and is registered, leaving the created extension at the older version.
_rereg_create_at_old_version() {
  # make regenerates the default version's file from sql/pgxntool-test.sql, so
  # that file has to hold the 0.1.0 script while 0.1.0 is the default.
  cp "$REREG_BACKUP/sql/pgxntool-test--0.1.0.sql" "$TEST_REPO/sql/pgxntool-test.sql"
  _rereg_set_control default_version 0.1.0
  _rereg_register
  _rereg_create_extension
  cp "$REREG_BACKUP/sql/pgxntool-test.sql" "$TEST_REPO/sql/pgxntool-test.sql"
  _rereg_set_control default_version 0.1.1
  _rereg_register
}

@test "pgtle-install: make run-pgtle succeeds when the extension is already registered and created" {
  # pg_tle cannot unregister/re-register an extension that has been created
  # with CREATE EXTENSION, so re-running registration must not try to.
  # Establish "registered and created" regardless of earlier tests' state.
  _rereg_start
  run make pgtle
  assert_success
  run make run-pgtle
  assert_success
  run psql -X -v ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS \"pgxntool-test\";"
  assert_success

  # The actual check: registering again while the extension exists.
  run make run-pgtle
  if [ "$status" -ne 0 ]; then
    echo "make run-pgtle failed on already-created extension (status $status)" >&2
    echo "Output:" >&2
    echo "$output" >&2
  fi
  assert_success
}

@test "pgtle-install: changed default version SQL is an error, with the extension created or not" {
  _rereg_start
  _rereg_register

  local created
  for created in no yes; do
    if [ "$created" = yes ]; then
      _rereg_create_extension
    fi
    echo "-- changed ($created)" >> "$TEST_REPO/sql/pgxntool-test--0.1.1.sql"
    _rereg_register fail
    assert_contains "$output" "pgxntool-test--0.1.1.sql is already registered with different SQL"
    assert_contains "$output" "DROP EXTENSION IF EXISTS \"pgxntool-test\"; SELECT pgtle.uninstall_extension('pgxntool-test');"
    run _rereg_script_text "pgxntool-test--0.1.1.sql"
    assert_success
    [[ "$output" != *"-- changed"* ]]
    cp -a "$REREG_BACKUP/sql/pgxntool-test--0.1.1.sql" "$TEST_REPO/sql/"
  done
}

@test "pgtle-install: changed upgrade SQL is an error" {
  _rereg_start
  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.0--0.1.1.sql"
  _rereg_register fail
  assert_contains "$output" "pgxntool-test--0.1.0--0.1.1.sql is already registered with different SQL"
  run _rereg_script_text "pgxntool-test--0.1.0--0.1.1.sql"
  assert_success
  [[ "$output" != *"-- changed"* ]]
}

@test "pgtle-install: running the error's hint SQL lets the changed SQL register" {
  _rereg_start
  _rereg_register
  _rereg_create_extension

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.1.sql"
  _rereg_register fail

  run psql -X -v ON_ERROR_STOP=1 -c "DROP EXTENSION IF EXISTS \"pgxntool-test\"; SELECT pgtle.uninstall_extension('pgxntool-test');"
  assert_success
  _rereg_register
  run _rereg_script_text "pgxntool-test--0.1.1.sql"
  assert_success
  assert_contains "$output" "changed"
}

@test "pgtle-install: a lower-sorting new default version registers when only 'stable' is registered" {
  # '1.0.0' sorts before 'stable', so it becomes the base version; it must
  # still register (that version isn't registered) and become the default.
  _rereg_start

  rm -f "$TEST_REPO"/sql/pgxntool-test--*.sql
  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--stable.sql"
  _rereg_set_control default_version stable
  _rereg_register

  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--1.0.0.sql"
  _rereg_set_control default_version 1.0.0
  _rereg_register

  run psql -X -tAc "SELECT string_agg(version, ',' ORDER BY version) FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test';"
  assert_success
  [ "$output" = "1.0.0,stable" ]
  run psql -X -tAc "SELECT default_version FROM pgtle.available_extensions() WHERE name = 'pgxntool-test';"
  assert_success
  [ "$output" = "1.0.0" ]
}

@test "pgtle-install: a new default version registers a new 'requires' entry for a created extension" {
  # install_extension_version_sql doesn't touch control data, so the default
  # version has to go through install_extension for this to land. pg_tle
  # older than 1.4.0 can't do that, so there it is an error instead.
  _rereg_start
  _rereg_register
  _rereg_create_extension

  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--0.1.2.sql"
  _rereg_set_control default_version 0.1.2
  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  if ! _pgtle_at_least 1.4.0; then
    _rereg_register fail
    assert_contains "$output" "pgxntool-test is registered with requires"
    return
  fi
  _rereg_register

  run psql -X -tAc "SELECT requires::text FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test' AND version = '0.1.2';"
  assert_success
  assert_contains "$output" "pgxntool_test_other"
}

@test "pgtle-install: a changed 'requires' for the already-registered default version is an error" {
  _rereg_start
  _rereg_register

  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  _rereg_register fail
  assert_contains "$output" "pgxntool-test is registered with requires"
  assert_contains "$output" "uninstall_extension('pgxntool-test')"
}

@test "pgtle-install: a version reachable only through an upgrade path registers its full script" {
  # available_extension_versions() lists 1.1 once 1.0--1.1 is registered, but
  # there is no 1.1 script function yet; the existence check must not trust it.
  _rereg_start
  rm -f "$TEST_REPO"/sql/pgxntool-test--*.sql
  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--1.0.sql"
  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--1.0--1.1.sql"
  _rereg_set_control default_version 1.0
  _rereg_register

  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--1.1.sql"
  _rereg_set_control default_version 1.1
  _rereg_register

  run psql -X -tAc "SELECT to_regprocedure('pgtle.\"pgxntool-test--1.1.sql\"()') IS NOT NULL;"
  assert_success
  [ "$output" = t ]
}

@test "pgtle-install: the 1.0.0-1.4.0 file errors on a changed 'requires' with a new default version, first run" {
  # Runs the generated 1.0.0-1.4.0 file directly, whatever pg_tle is installed.
  _rereg_start
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  local f="$TEST_REPO/pg_tle/1.0.0-1.4.0/pgxntool-test.sql"

  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success
  run psql -X -tAc "SELECT count(*) FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test';"
  assert_success
  [ "$output" -eq 1 ]
  local before="$output"

  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--0.1.2.sql"
  _rereg_set_control default_version 0.1.2
  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_failure
  assert_contains "$output" "pgxntool-test is registered with requires"
  assert_contains "$output" "uninstall_extension('pgxntool-test')"
  run psql -X -tAc "SELECT count(*) FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test';"
  assert_success
  [ "$output" = "$before" ]
}

@test "pgtle-install: a changed 'schema' for the already-registered default version is an error (pg_tle 1.5.0+)" {
  _rereg_start
  _rereg_set_control schema pgxntool_test_s1
  _rereg_register

  _rereg_set_control schema pgxntool_test_s2
  # Older pg_tle has no schema parameter, so the generated SQL can't check it.
  run make pgtle
  assert_success
  if _pgtle_at_least 1.5.0; then
    run make run-pgtle
    assert_failure
    assert_contains "$output" "pgxntool-test is registered with schema pgxntool_test_s1"
    assert_contains "$output" "uninstall_extension('pgxntool-test')"
  else
    run make run-pgtle
    assert_success
  fi
}

# Default version 'stable' plus a numbered version and an upgrade path to it.
_rereg_use_stable() {
  echo "SELECT 'stable';" > "$TEST_REPO/sql/pgxntool-test--stable.sql"
  echo "SELECT 'upgrade';" > "$TEST_REPO/sql/pgxntool-test--0.1.0--stable.sql"
  _rereg_set_control default_version stable
}
# $1 = script, $2 = text the registered SQL must contain
_rereg_assert_script_has() {
  run _rereg_script_text "$1"
  assert_success
  [[ "$output" == *"$2"* ]]
}

@test "pgtle-install: changed 'stable' SQL re-registers when the extension isn't created" {
  _rereg_start
  _rereg_use_stable
  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--stable.sql"
  _rereg_register
  _rereg_assert_script_has "pgxntool-test--stable.sql" "changed"
}

@test "pgtle-install: changed upgrade SQL to 'stable' re-registers when the extension isn't created" {
  _rereg_start
  _rereg_use_stable
  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.0--stable.sql"
  _rereg_register
  _rereg_assert_script_has "pgxntool-test--0.1.0--stable.sql" "changed"
}

@test "pgtle-install: changed upgrade SQL from 'stable' is an error (only paths that end at it re-register)" {
  _rereg_start
  _rereg_use_stable
  echo "SELECT 'from';" > "$TEST_REPO/sql/pgxntool-test--stable--0.1.1.sql"
  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--stable--0.1.1.sql"
  _rereg_register fail
  assert_contains "$output" "pgxntool-test--stable--0.1.1.sql is already registered with different SQL"
}

@test "pgtle-install: a changed 'requires' re-registers with a 'stable' default when not created (an error before pg_tle 1.4.0)" {
  _rereg_start
  _rereg_use_stable
  _rereg_register

  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  if ! _pgtle_at_least 1.4.0; then
    # install_extension can't refresh requires there, so the error stays
    _rereg_register fail
    assert_contains "$output" "pgxntool-test is registered with requires"
    return
  fi
  _rereg_register
  run psql -X -tAc "SELECT requires::text FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test' AND version = 'stable';"
  assert_success
  assert_contains "$output" "pgxntool_test_other"
}

@test "pgtle-install: an older version's install file is not registered, so changing it is ignored" {
  _rereg_start
  _rereg_use_stable
  _rereg_register
  run psql -X -tAc "SELECT to_regprocedure('pgtle.\"pgxntool-test--0.1.0.sql\"()') IS NOT NULL;"
  assert_success
  [ "$output" = f ]

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.0.sql"
  _rereg_register
}

@test "pgtle-install: with the extension created, changed 'stable' SQL is an error and unchanged SQL succeeds" {
  _rereg_start
  _rereg_use_stable
  _rereg_register
  _rereg_create_extension

  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--stable.sql"
  _rereg_register fail
  assert_contains "$output" "pgxntool-test--stable.sql is already registered with different SQL"
  run _rereg_script_text "pgxntool-test--stable.sql"
  assert_success
  [[ "$output" != *"-- changed"* ]]
}

@test "pgtle-install: with an empty list, changed 'stable' SQL is an error even when not created" {
  _rereg_start
  _rereg_use_stable
  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--stable.sql"
  # run-pgtle regenerates (pgtle is phony), so the setting goes on this call
  run make run-pgtle PGXNTOOL_PGTLE_REREGISTER_VERSIONS=
  assert_failure
  assert_contains "$output" "pgxntool-test--stable.sql is already registered with different SQL"
}

@test "pgtle-install: a custom list re-registers a numbered default version and the paths ending at it" {
  _rereg_start
  _rereg_register

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.1.sql"
  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.0--0.1.1.sql"
  run make run-pgtle PGXNTOOL_PGTLE_REREGISTER_VERSIONS="stable 0.1.1"
  assert_success
  _rereg_assert_script_has "pgxntool-test--0.1.1.sql" "changed"
  _rereg_assert_script_has "pgxntool-test--0.1.0--0.1.1.sql" "changed"
}

@test "pgtle-install: a version registered earlier is left alone when a new default is registered" {
  # The user flow: 0.1.0 is the default when registered and created, then 0.1.1 takes over.
  _rereg_start
  _rereg_create_at_old_version
  run _rereg_script_text "pgxntool-test--0.1.0.sql"
  assert_success
  local before="$output"

  # A changed 0.1.0 file is neither compared nor replaced, and no 0.1.0 call appears.
  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.0.sql"
  _rereg_register
  run _rereg_script_text "pgxntool-test--0.1.0.sql"
  assert_success
  [ "$output" = "$before" ]
  run psql -X -tAc "SELECT default_version FROM pgtle.available_extensions() WHERE name = 'pgxntool-test';"
  assert_success
  [ "$output" = "0.1.1" ]

  # 0.1.0 -> 0.1.1 still works, through the registered upgrade script.
  run psql -X -v ON_ERROR_STOP=1 -c "ALTER EXTENSION \"pgxntool-test\" UPDATE TO '0.1.1';"
  assert_success
  run psql -X -tAc "SELECT to_regprocedure('public.\"pgxntool-test\"(bigint, bigint)') IS NOT NULL;"
  assert_success
  [ "$output" = t ]
}

@test "pgtle-install: the 1.0.0-1.4.0 file re-registers 'stable' alone without a false requires error" {
  # Runs the generated file directly, whatever pg_tle is installed.
  _rereg_start
  rm -f "$TEST_REPO"/sql/pgxntool-test--*.sql
  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--stable.sql"
  _rereg_set_control default_version stable
  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  local f="$TEST_REPO/pg_tle/1.0.0-1.4.0/pgxntool-test.sql"
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--stable.sql"
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success
  _rereg_assert_script_has "pgxntool-test--stable.sql" "changed"

  # The file can't refresh requires, so a listed default keeps that error
  echo "-- changed again" >> "$TEST_REPO/sql/pgxntool-test--stable.sql"
  _rereg_set_control requires "plpgsql, pgxntool_test_third"
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_failure
  assert_contains "$output" "pgxntool-test is registered with requires"
}

@test "pgtle-install: the 1.4.0-1.5.0 file re-registers 'stable' when the extension isn't created" {
  # Runs the generated file directly, whatever pg_tle is installed.
  _rereg_start
  rm -f "$TEST_REPO"/sql/pgxntool-test--*.sql
  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--stable.sql"
  _rereg_set_control default_version stable
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.4.0-1.5.0
  assert_success
  local f="$TEST_REPO/pg_tle/1.4.0-1.5.0/pgxntool-test.sql"
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success

  # Touching the control file regenerates the default version's SQL, so change it first.
  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--stable.sql"
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.4.0-1.5.0
  assert_success
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success
  _rereg_assert_script_has "pgxntool-test--stable.sql" "changed"
}

# Force mode (PGXNTOOL_PGTLE_FORCE=yes)

@test "pgtle-install: force replaces a changed, already-registered upgrade script while the extension is created at the older version" {
  _rereg_start
  _rereg_create_at_old_version

  echo "CREATE TABLE pgxntool_test_forced(x int);" >> "$TEST_REPO/sql/pgxntool-test--0.1.0--0.1.1.sql"
  _rereg_register fail
  assert_contains "$output" "pgxntool-test--0.1.0--0.1.1.sql is already registered with different SQL"
  assert_contains "$output" "PGXNTOOL_PGTLE_FORCE"

  PGXNTOOL_PGTLE_FORCE=yes _rereg_register
  [[ "$output" != *"kept the registered SQL"* ]]
  _rereg_assert_script_has "pgxntool-test--0.1.0--0.1.1.sql" "pgxntool_test_forced"

  run psql -X -v ON_ERROR_STOP=1 -c "ALTER EXTENSION \"pgxntool-test\" UPDATE TO '0.1.1';"
  assert_success
  run psql -X -tAc "SELECT to_regclass('pgxntool_test_forced') IS NOT NULL;"
  assert_success
  [ "$output" = "t" ]
}

@test "pgtle-install: force with nothing changed gives no warning" {
  _rereg_start
  _rereg_register
  _rereg_create_extension
  PGXNTOOL_PGTLE_FORCE=yes _rereg_register
  [[ "$output" != *WARNING* ]]
}

# The README's "Recovering when an old version is created" procedure
@test "pgtle-install: force recovers when a script the created extension upgrades through changed and a new default version is added" {
  _rereg_start
  run psql -X -v ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS hstore;"
  assert_success
  _rereg_create_at_old_version
  local oid_before
  oid_before=$(psql -X -tAc "SELECT oid FROM pg_extension WHERE extname = 'pgxntool-test';")

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.0--0.1.1.sql"
  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--0.1.2.sql"
  echo "CREATE TABLE pgxntool_test_recovered(x int);" > "$TEST_REPO/sql/pgxntool-test--0.1.0--0.1.2.sql"
  _rereg_set_control default_version 0.1.2
  _rereg_set_control requires "plpgsql, hstore"

  _rereg_register fail
  assert_contains "$output" "pgxntool-test--0.1.0--0.1.1.sql is already registered with different SQL"

  PGXNTOOL_PGTLE_FORCE=yes _rereg_register
  local force_output="$output"
  _rereg_assert_script_has "pgxntool-test--0.1.0--0.1.1.sql" "changed"
  if ! _pgtle_at_least 1.4.0; then
    assert_contains "$force_output" "the registered requires/schema stay as they are"
  fi
  run psql -X -tAc "SELECT version FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test' AND version = '0.1.2';"
  assert_success
  [ "$output" = "0.1.2" ]

  run psql -X -v ON_ERROR_STOP=1 -c "ALTER EXTENSION \"pgxntool-test\" UPDATE TO '0.1.2';"
  assert_success
  run psql -X -tAc "SELECT extversion || ' ' || (oid = $oid_before) || ' ' || (to_regclass('pgxntool_test_recovered') IS NOT NULL) FROM pg_extension WHERE extname = 'pgxntool-test';"
  assert_success
  [ "$output" = "0.1.2 true true" ]

  psql -X -c "DROP EXTENSION IF EXISTS \"pgxntool-test\"; DROP EXTENSION IF EXISTS hstore;" >/dev/null
}

@test "pgtle-install: force keeps a changed default version script that the created extension depends on (pg_tle 1.3.2+)" {
  _rereg_start
  _rereg_register
  _rereg_create_extension

  echo "-- changed" >> "$TEST_REPO/sql/pgxntool-test--0.1.1.sql"
  _rereg_register fail
  PGXNTOOL_PGTLE_FORCE=yes _rereg_register
  if _pgtle_at_least 1.3.2; then
    assert_contains "$output" "pgxntool-test--0.1.1.sql: kept the registered SQL"
    run _rereg_script_text pgxntool-test--0.1.1.sql
    assert_success
    [[ "$output" != *"-- changed"* ]]
  else
    _rereg_assert_script_has "pgxntool-test--0.1.1.sql" "changed"
  fi
}

@test "pgtle-install: the 1.0.0-1.4.0 file with force warns instead of erroring on a changed 'requires', and registers the new version" {
  _rereg_start
  run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  local f="$TEST_REPO/pg_tle/1.0.0-1.4.0/pgxntool-test.sql"
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success

  echo "SELECT 1;" > "$TEST_REPO/sql/pgxntool-test--0.1.2.sql"
  _rereg_set_control default_version 0.1.2
  _rereg_set_control requires "plpgsql, pgxntool_test_other"
  PGXNTOOL_PGTLE_FORCE=yes run make pgtle PGXNTOOL_PGTLE_VERSION=1.0.0-1.4.0
  assert_success
  run psql -X -v ON_ERROR_STOP=1 -f "$f"
  assert_success
  assert_contains "$output" "WARNING"
  assert_contains "$output" "the registered requires/schema stay as they are"
  run psql -X -tAc "SELECT count(*) FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test' AND version = '0.1.2';"
  assert_success
  [ "$output" = "1" ]
}

@test "pgtle-install: a register function name with a leading digit, upper case, space and double quote registers" {
  _rereg_start
  PGXNTOOL_PGTLE_REGISTER_FUNCTION_NAME='1 My"Name' _rereg_register
  run psql -X -tAc "SELECT count(*) FROM pgtle.available_extension_versions() WHERE name = 'pgxntool-test';"
  assert_success
  [ "$output" -eq 1 ]
}

@test "pgtle-install: the generated file can run twice in one psql session" {
  # Proves the generated file drops its pg_temp register function again.
  _rereg_start
  run make pgtle
  assert_success

  local dir
  dir=$("$TEST_REPO/pgxntool/pgtle.sh" --get-dir \
    "$(psql -X -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_tle';" | tr -d '[:space:]')")
  run psql -X -v ON_ERROR_STOP=1 -f "$dir/pgxntool-test.sql" -f "$dir/pgxntool-test.sql"
  assert_success
}

@test "pgtle-install: print-pgtle falls back to the installed pg_tle version (issue #21)" {
  # No PGXNTOOL_PGTLE_TARGET_VERSION set: print-pgtle's own Makefile wiring
  # must fall back to pgtle.sh --get-version to detect the installed pg_tle
  # version, then select and print that version's directory content.
  # --get-version's/--get-dir's own decision logic is covered by
  # 04-pgtle.bats's call_pgtle_function unit tests; this only proves
  # print-pgtle's DB-fallback path is wired correctly end-to-end.
  if ! ensure_pgtle_extension; then
    skip "pg_tle extension cannot be created: $PGTLE_EXTENSION_ERROR"
  fi

  local installed_version
  installed_version=$(psql -X -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_tle';" | tr -d '[:space:]')
  local expected_dir
  expected_dir=$("$TEST_REPO/pgxntool/pgtle.sh" --get-dir "$installed_version")

  # --separate-stderr: pgtle.sh's own progress messages (from the 'pgtle'
  # prerequisite target) go to stderr, so the default merged-output mode
  # would pollute $output with them ahead of the actual SQL content.
  # --no-print-directory: required when make is invoked recursively (this
  # suite runs under an outer `make test-all`) -- see the dedicated
  # regression test in 04-pgtle.bats for why.
  run --separate-stderr make --no-print-directory print-pgtle
  assert_success

  printf '%s\n' "$output" > "$BATS_TEST_TMPDIR/print-pgtle-dbfallback.out"
  run diff "$BATS_TEST_TMPDIR/print-pgtle-dbfallback.out" "$expected_dir/pgxntool-test.sql"
  assert_success
}

@test "pgtle-install: print-pgtle errors cleanly when pg_tle is not installed and no target version is set" {
  # With pg_tle genuinely absent and PGXNTOOL_PGTLE_TARGET_VERSION unset,
  # print-pgtle has no way to pick a directory. It must fail loudly (clear
  # stderr message, no stdout) rather than silently printing nothing or
  # picking a wrong directory.
  #
  # Drops the shared pg_tle extension - matches the pattern already used by
  # test-pgtle-versions.bats. Placed last (before final cleanup) so no
  # later test in this file depends on pg_tle staying installed; every test
  # here that needs pg_tle calls ensure_pgtle_extension() itself, which
  # self-heals by recreating it.
  run psql -X -c "DROP EXTENSION IF EXISTS pg_tle CASCADE;"
  assert_success
  reset_pgtle_cache

  # --no-print-directory: see comment in the test above.
  run --separate-stderr make --no-print-directory print-pgtle
  assert_failure
  [ -z "$output" ]
  assert_contains "$stderr" "pg_tle version not specified and pg_tle is not installed"
}

@test "pgtle-install: test cleanup" {
  # Clean up test extension
  run psql -X -c "DROP EXTENSION IF EXISTS \"pgxntool-test\";"
  # Don't fail if extension doesn't exist
  [ "$status" -eq 0 ] || [ "$status" -eq 1 ]
}

# vi: expandtab sw=2 ts=2
