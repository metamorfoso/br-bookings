# Agent notes

## Dev server

The Rails dev server is managed by T3 Code's **Dev** action, not by you.

- Never start, restart, or stop the server: no `bin/rails server`, `bin/dev`,
  `puma`, `bin/rails restart`, `kill`, or `lsof` against port 3000.
- Assume the app is already running at http://localhost:3000 when you need it.
- When a change genuinely needs a restart (gems, initializers, `config/`), finish
  the work and tell the user to press the Reload shortcut. Do not restart it
  yourself.
- Do not run `bin/setup`. It runs `db:prepare` against the shared
  `br_bookings_development` database that every checkout uses.

## Checks

Use `bin/rails test`, `bin/rubocop`, and `bin/e2e`. None of them need the dev
server.
