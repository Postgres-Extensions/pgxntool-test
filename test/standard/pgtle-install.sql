/*
 * Test: pg_tle installation and functionality
 * Tests that pg_tle registration SQL files work correctly:
 * - CREATE EXTENSION works after registration
 * - Extension functions exist in base version
 * (Upgrades from an older registered version are tested in pgtle-install.bats.)
 */

-- No status messages
\set QUIET true
-- Verbose error messages
\set VERBOSITY verbose
-- Revert all changes on failure
\set ON_ERROR_ROLLBACK 1
\set ON_ERROR_STOP true

\pset format unaligned
\pset tuples_only true
\pset pager off

BEGIN;

-- Set up pgTap
SET client_min_messages = WARNING;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'tap') THEN
    CREATE SCHEMA tap;
  END IF;
END
$$;

SET search_path = tap, public;
CREATE EXTENSION IF NOT EXISTS pgtap SCHEMA tap;

-- Declare test plan (6 tests total: 1 setup + 5 actual tests)
SELECT plan(6);

-- Ensure pg_tle extension exists
SELECT lives_ok(
  $lives_ok$CREATE EXTENSION IF NOT EXISTS pg_tle$lives_ok$,
  'pg_tle extension should exist or be created'
);

/*
 * Registration is done by make run-pgtle, which should be run before this test.
 * Create the extension at its default version, then check it.
 */
SELECT lives_ok(
  $lives_ok$DROP EXTENSION IF EXISTS "pgxntool-test" CASCADE; CREATE EXTENSION "pgxntool-test"$lives_ok$,
  'should create extension at its default version'
);

-- Test 1: Verify the extension is installed
SELECT has_extension(
  'pgxntool-test',
  'Extension should be available after registration'
);

-- Test 2: Verify extension was created with correct default version
SELECT is(
  (SELECT extversion FROM pg_extension WHERE extname = 'pgxntool-test'),
  '0.1.1',
  'Extension should be created with default version 0.1.1'
);

-- Functions are looked up on search_path: pg_tle before 1.5.0 ignores the
-- control file's schema and creates objects in the first search_path schema.

-- Test 3: Verify int function exists in base version
SELECT has_function(
  'pgxntool-test',
  ARRAY['int', 'int'],
  'int version of pgxntool-test function should exist in base version'
);

-- Test 4: Verify the bigint function exists in the default version
SELECT has_function(
  'pgxntool-test',
  ARRAY['bigint', 'bigint'],
  'bigint version should exist in the default version 0.1.1'
);

SELECT finish();

-- vi: expandtab ts=2 sw=2
