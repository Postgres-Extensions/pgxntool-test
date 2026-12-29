#!/usr/bin/env bats

# Test: pgtle.sh --register-function - pure script-logic unit tests
#
# Invokes pgxntool's pgtle.sh directly against a bare scratch directory -- no
# foundation environment, no `make`, no PostgreSQL. Whether the generated SQL
# behaves correctly against pg_tle is covered in pgtle-install.bats.

load ../lib/helpers
load ../lib/assertions

setup_file() {
  setup_topdir
  load_test_env "pgtle-register-function"
}

setup() {
  load_test_env "pgtle-register-function"
  export SCRIPT="$PGXNREPO/pgtle.sh"
  export DEFAULT_NAME="pgxntool_pgtle_register_extension_script"

  export TESTDIR="$BATS_TEST_TMPDIR/testdir"
  mkdir -p "$TESTDIR/sql"
  echo "default_version = '1.0'" > "$TESTDIR/vext.control"
  echo "SELECT 1;" > "$TESTDIR/sql/vext--1.0.sql"
  echo "SELECT 2;" > "$TESTDIR/sql/vext--0.9.sql"
  echo "SELECT 3;" > "$TESTDIR/sql/vext--0.9--1.0.sql"
  cd "$TESTDIR"
}

@test "pgtle.sh --register-function: default name is used for the create, every call and the drop" {
  run "$SCRIPT" --extension vext --pgtle-version 1.5.0+
  assert_success
  local file=pg_tle/1.5.0+/vext.sql

  # CREATE + 3 calls (2 versions, 1 upgrade) + DROP
  [ "$(grep -c "pg_temp\.\"$DEFAULT_NAME\"(" "$file")" -eq 5 ]
  grep -q "^CREATE FUNCTION pg_temp\.\"$DEFAULT_NAME\"(" "$file"
  grep -q "^DROP FUNCTION pg_temp\.\"$DEFAULT_NAME\"(text, text, text);" "$file"
}

@test "pgtle.sh --register-function: custom name replaces the default everywhere" {
  run "$SCRIPT" --extension vext --pgtle-version 1.5.0+ --register-function my_name
  assert_success
  local file=pg_tle/1.5.0+/vext.sql

  [ "$(grep -c "$DEFAULT_NAME" "$file")" -eq 0 ]
  [ "$(grep -c "pg_temp\.\"my_name\"(" "$file")" -eq 5 ]
  grep -q "^CREATE FUNCTION pg_temp\.\"my_name\"(" "$file"
  grep -q "^DROP FUNCTION pg_temp\.\"my_name\"(text, text, text);" "$file"
}

@test "pgtle.sh --register-function: invalid names are rejected" {
  local name long
  long=$(printf 'a%.0s' $(seq 64))
  for name in "My_Name" "1name" "my-name" "my name" "my.name" 'pg_temp.x' "$long"; do
    rm -rf pg_tle
    run "$SCRIPT" --extension vext --register-function "$name"
    assert_failure_with_status 1
    assert_contains "$output" "Invalid --register-function name"
    [ ! -e pg_tle ]
  done

  # 63 characters is the limit and is accepted
  run "$SCRIPT" --extension vext --register-function "${long:1}"
  assert_success
}

@test "pgtle.sh --register-function: missing value is rejected" {
  run "$SCRIPT" --extension vext --register-function
  assert_failure_with_status 1
  assert_contains "$output" "register-function requires a value"

  run "$SCRIPT" --extension vext --register-function ""
  assert_failure_with_status 1
  assert_contains "$output" "register-function requires a value"
  [ ! -e pg_tle ]
}

# $1 = expected array literal; the setting under test comes from the caller's environment
_reregister_array_is() {
  rm -rf pg_tle
  run "$SCRIPT" --extension vext --pgtle-version 1.5.0+
  assert_success
  grep -qF "c_reregister_versions CONSTANT text[] := $1;" pg_tle/1.5.0+/vext.sql
}

@test "PGXNTOOL_PGTLE_REREGISTER_VERSIONS: default is 'stable'; custom and empty lists appear in the generated file" {
  unset PGXNTOOL_PGTLE_REREGISTER_VERSIONS
  _reregister_array_is "ARRAY['stable']"
  PGXNTOOL_PGTLE_REREGISTER_VERSIONS="stable  1.0 1.0.0-rc1+x_y" _reregister_array_is "ARRAY['stable','1.0','1.0.0-rc1+x_y']"
  PGXNTOOL_PGTLE_REREGISTER_VERSIONS="" _reregister_array_is "ARRAY[]::text[]"
}

@test "PGXNTOOL_PGTLE_REREGISTER_VERSIONS: entries outside letters, digits and . _ + - are rejected" {
  local value
  for value in "stable a'b" 'a$pgxntool_pgtle_body$' 'b\c' '*' 'a;b' 'a"b'; do
    rm -rf pg_tle
    PGXNTOOL_PGTLE_REREGISTER_VERSIONS="$value" run "$SCRIPT" --extension vext
    assert_failure_with_status 1
    assert_contains "$output" "Invalid PGXNTOOL_PGTLE_REREGISTER_VERSIONS entry"
    [ ! -e pg_tle ]
  done
}

@test "PGXNTOOL_PGTLE_REREGISTER_VERSIONS: entry check rejects non-ASCII letters" {
  # Only a locale like en_US.UTF-8 accepts ß without pgtle.sh's LC_ALL=C, so where that locale is
  # missing (as on CI) this test passes but can't detect a missing pin.
  local utf8_locale=C
  if locale -a | grep -i '^en_US\.utf-\?8$' >/dev/null; then utf8_locale=en_US.UTF-8; fi
  LC_ALL="$utf8_locale" PGXNTOOL_PGTLE_REREGISTER_VERSIONS='ß' run "$SCRIPT" --extension vext
  assert_failure_with_status 1
  assert_contains "$output" "Invalid PGXNTOOL_PGTLE_REREGISTER_VERSIONS entry"
  [ ! -e pg_tle ]
}

# vi: expandtab sw=2 ts=2
