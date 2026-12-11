# Deployment

br-bookings runs on one Vultr VPS. Kamal builds an `amd64` image, pushes it to Docker Hub, and starts it behind `kamal-proxy`. `kamal-proxy` terminates TLS with a Let's Encrypt certificate. PostgreSQL 17 runs as a Kamal accessory on the same host.

The app is at <https://45.63.28.238.sslip.io>. The `sslip.io` hostname resolves to the VPS IP, so it needs no DNS record. If the IP changes, update `proxy.host` in `config/deploy.yml` and redeploy.

## What runs on the host

| Component | Name | Notes |
|---|---|---|
| App | `br-bookings-web-<version>` | Puma and Thruster on port 80 inside the container. |
| Proxy | `kamal-proxy` | Terminates TLS and routes the `sslip.io` hostname to the app. |
| Database | `br-bookings-db` | `postgres:17` accessory. Listens on `127.0.0.1:5432` on the host. |
| Uploads | `br_bookings_storage` volume | Mounted at `/rails/storage`. Active Storage uses `:local`. |
| Database files | accessory `data` volume | Mounted at `/var/lib/postgresql/data`. |

Production uses three databases in the same cluster: `br_bookings_production`, `br_bookings_production_cache`, and `br_bookings_production_queue`.

Solid Queue runs inside Puma because `config/deploy.yml` sets `SOLID_QUEUE_IN_PUMA=true`.

## Payments

Production runs the stub payment provider because Stripe is not configured yet. `config/deploy.yml` sets `PAYMENT_PROCESSOR=stub`.

The stub takes no money. Anyone who reaches the test checkout can confirm a booking for free, so treat production bookings as unpaid until Stripe is live.

The stub keeps its checkout sessions in process memory. Run one Puma process, which is the default because `WEB_CONCURRENCY` is unset. A second worker or web container cannot see sessions created by the first. A deploy or restart drops open stub sessions.

To switch to Stripe, set `PAYMENT_PROCESSOR=stripe`, add `STRIPE_SECRET_KEY` and `STRIPE_WEBHOOK_SECRET` to `.kamal/secrets`, remove the temporary stub line in `config/deploy.yml`, and redeploy.

## Secrets

`config/deploy.yml` reads secrets from `.kamal/secrets`. That file is gitignored, so create it on every machine that deploys.

| Secret | Used by | Value |
|---|---|---|
| `KAMAL_REGISTRY_PASSWORD` | Registry login | Docker Hub access token for `metamorfoso`. |
| `RAILS_MASTER_KEY` | App | Contents of `config/master.key`. |
| `MEMBER_BOOKING_CREDENTIAL` | App | Shared code members use to unlock member booking. |
| `BR_BOOKINGS_DATABASE_PASSWORD` | App | Password for the `br_bookings` Postgres role. |
| `POSTGRES_PASSWORD` | Database accessory | Password for the same Postgres role. Keep it equal to `BR_BOOKINGS_DATABASE_PASSWORD`. |

The app connects to `br-bookings-db` because the deploy config sets `DB_HOST` to that name. The two password values must match because both configure the `br_bookings` role. Changing them after the first boot does not change the password stored in Postgres.

## Two-factor authentication

`config/deploy.yml` sets `ADMIN_MFA_ENABLED: "false"`. The code for TOTP
sign-in is deployed either way; the flag decides whether a password alone
signs an admin in. Enroll every admin from **Security** in the admin UI first,
then set the flag to `"true"` and redeploy. See [admin.md](admin.md) for the
enrollment and recovery steps.

## First deploy

Before the first deploy, check these:

- Docker is running on your machine.
- `~/.ssh/vultr` is authorized for `root` at `45.63.28.238`.
- Ports 80 and 443 are open in the Vultr firewall.

Then run:

```bash
kamal setup
```

`kamal setup` installs Docker on the host, boots the database accessory, pushes secrets, deploys the app, and requests the TLS certificate. The certificate request needs the hostname to resolve to the VPS and ports 80 and 443 to be reachable.

## Deploy a change

```bash
kamal deploy
```

The container entrypoint runs `bin/rails db:prepare` when the container starts as a Rails server, so migrations run during deploy. `kamal-proxy` keeps the old container running until the new one passes its health check.

## Common operations

```bash
kamal app logs -f
kamal app exec --interactive --reuse "bin/rails console"
kamal app exec --interactive --reuse "bash"
kamal app restart
kamal accessory logs db
kamal accessory exec db "psql -U br_bookings -d br_bookings_production"
kamal details
kamal app containers
```

To roll back, pass a version from `kamal app containers`:

```bash
kamal rollback <version>
```

## Admin account

Create an admin in the deployed container after the image that contains
the task is running:

```bash
kamal app exec --reuse --primary "bin/rails admin:bootstrap" -e ADMIN_EMAIL:'you@example.com' ADMIN_NAME:'Your Name' ADMIN_PASSWORD:'at least twelve characters'
```

Passwords, resets, the safer interactive form, and demo-account cleanup
are in [`admin.md`](admin.md).

## Persistent data

Postgres data and uploaded files live in Docker volumes on the VPS. A deploy does not remove them. Back up both, because production stores uploads on local disk rather than S3.

To dump the database over SSH:

```bash
ssh root@45.63.28.238 \
  "docker exec br-bookings-db pg_dump -U br_bookings -Fc br_bookings_production" \
  > br_bookings_production.dump
```

The upload volume is not covered by that dump. Copy the `br_bookings_storage` volume as well.
