// Package testdb centralizes access to the integration-test database so every
// DB-backed test goes through the same safety check.
package testdb

import (
	"context"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
)

// DSN returns ARGOSY_TEST_DATABASE_URL, skipping the test when it is unset.
// It refuses — fails, not skips — any database whose name does not end in
// "_test": the suites seed throwaway accounts and media rows, and a stray env
// var once left ~50 test_* accounts in the dev database (ARGY-169).
func DSN(t testing.TB) string {
	t.Helper()
	dsn := os.Getenv("ARGOSY_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set ARGOSY_TEST_DATABASE_URL to run DB-backed tests")
	}
	cfg, err := pgx.ParseConfig(dsn)
	if err != nil {
		t.Fatalf("testdb: parse ARGOSY_TEST_DATABASE_URL: %v", err)
	}
	if !strings.HasSuffix(cfg.Database, "_test") {
		t.Fatalf("testdb: refusing to run against database %q — ARGOSY_TEST_DATABASE_URL must name a *_test database", cfg.Database)
	}
	return dsn
}

// SchemaDSN is DSN narrowed to a schema of its own, created if needed. Packages
// run in parallel against one database, so a package whose tests turn on an
// instance-wide fact, such as which account owns the server, needs tables that
// no other package writes to (ARGY-324). Give each package one fixed name: the
// schema is kept between runs, like the shared one.
func SchemaDSN(t testing.TB, schema string) string {
	t.Helper()
	dsn := DSN(t)
	ctx := context.Background()
	conn, err := pgx.Connect(ctx, dsn)
	if err != nil {
		t.Fatalf("testdb: connect: %v", err)
	}
	defer func() { _ = conn.Close(ctx) }()
	if _, err := conn.Exec(ctx, `CREATE SCHEMA IF NOT EXISTS `+pgx.Identifier{schema}.Sanitize()); err != nil {
		t.Fatalf("testdb: create schema %s: %v", schema, err)
	}
	u, err := url.Parse(dsn)
	if err != nil || u.Scheme == "" {
		// The other form a DSN can take: "host=... dbname=...".
		return dsn + " search_path=" + schema
	}
	q := u.Query()
	q.Set("search_path", schema)
	u.RawQuery = q.Encode()
	return u.String()
}
