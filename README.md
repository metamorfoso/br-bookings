# br-bookings

Bookings system for a club with several lodges, rooms, and bunk beds.

The design is documented in [`architecture/`](architecture/) — read
`architecture/01-domain-model.md` (the domain), `architecture/03-stack.md`
(the technical stack), and `architecture/02-operations.md` (logging, access,
backups, deployment) before changing anything structural.

## Stack

| Layer | Choice |
|---|---|
| Framework | Rails 8.1 (LTS) |
| Language | Ruby 3.4 |
| Database | PostgreSQL 17 |
| Web server | Puma via Thruster |
| Reverse proxy | nginx (in front of Thruster) |
| Admin UI | ActiveAdmin |
| State machine | AASM |
| Background jobs | Solid Queue (in-Puma) |
| Asset pipeline | Propshaft |
| Deployment | Kamal |
| Templates | ERB + Rails mailer |
| Tests | Minitest |

## Local setup

Prerequisites: rbenv with Ruby 3.4.9, Homebrew PostgreSQL 17, and libvips
(for Active Storage image variants).

```bash
# 1. Ruby
rbenv install 3.4.12
rbenv global 3.4.12
gem install rails -v 8.1.4

# 2. Bundle
bundle install

# 3. Database
#    PostgreSQL 17 runs on port 5433 locally (see config/database.yml,
#    which reads PGPORT from the environment).
bin/rails db:prepare

# 4. Run
bin/rails server
```

The app is then on http://localhost:3000, with a health check at `/up`.

If PostgreSQL is on the default port, omit `PGPORT`.

## Tests and linting

```bash
bin/ci          # rubocop, bundler-audit, brakeman, tests, seeds
bin/rails test
bin/rubocop
```

## Background jobs

Solid Queue runs inside Puma; there is no separate worker process.

```bash
bin/jobs        # run the worker standalone (production uses SOLID_QUEUE_IN_PUMA)
```

Recurring tasks are configured in `config/recurring.yml`.

## Deployment

Kamal deploys the app as a Docker container. `config/deploy.yml` holds the
service definition; secrets come from `.kamal/secrets`.

```bash
bin/kamal deploy
```

nginx sits in front of Thruster and is responsible for TLS termination and
token redaction — see `architecture/03-stack.md` §6 and
`architecture/02-operations.md` §3.

## Configuration notes

- `config/application.rb` sets UUID primary keys for all models and the
  `Auckland` time zone. Both come from the domain model — see
  `architecture/03-stack.md` §4.2.
- `config/database.yml` reads `PGHOST` and `PGPORT` from the environment.
- Production credentials come from `config/credentials.yml.enc`; the
  decryption key (`config/master.key`) is **not** committed.
- Production object storage is configured via `S3_BUCKET`, `AWS_REGION`,
  `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`.

## Known limitations

- **libvips is not installed on this machine.** Active Storage image
  *variants* (thumbnails) will fail locally until libvips is available.
  The production image installs `libvips` from apt, so this affects local
  development only. Installing vips via Homebrew currently requires the
  Xcode Command Line Tools at `/Library/Developer/CommandLineTools`.
