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

## Email (Amazon SES)

Transactional email goes through Amazon SES v2 in `ap-southeast-2` (Sydney),
the same region as the VPS. Action Mailer composes the message; SES delivers
it. Booker email is queued with `deliver_later` through `MailDeliveryJob`,
which retries transient SES errors, so a slow or failing send never blocks a
request.

The code side is configured. The remaining steps are AWS and DNS.

### 1. Verify the sending domain

Choose the sending domain. It can be the registrable domain or a subdomain
such as `mail.<domain>`. Create a domain identity for it in the SES console
and publish the records SES generates. The shape is:

| Purpose | Type | Name | Value |
|---|---|---|---|
| DKIM (three records) | CNAME | `<token>._domainkey.<sending-domain>` | `<token>.dkim.amazonses.com` |
| MAIL FROM | MX | `mail.<sending-domain>` | `10 feedback-smtp.ap-southeast-2.amazonses.com` |
| MAIL FROM SPF | TXT | `mail.<sending-domain>` | `v=spf1 include:amazonses.com ~all` |
| DMARC | TXT | `_dmarc.<sending-domain>` | `v=DMARC1; p=none; rua=mailto:dmarc@<sending-domain>` |

The DKIM tokens are generated per identity. Copy the three CNAMEs SES shows;
do not invent them. A subdomain identity keeps the apex untouched and is
enough for sending. `From` addresses must be on `<sending-domain>`.

### 2. Create the IAM key

Create a user with no console access and one access key. Grant only the
sending actions on the verified identity:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": ["ses:SendEmail", "ses:SendRawEmail"],
    "Resource": "arn:aws:ses:ap-southeast-2:<account>:identity/<domain>"
  }]
}
```

Put the key in `.kamal/secrets`:

```sh
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
```

Then uncomment the two entries under `env.secret` in `config/deploy.yml` and
redeploy. Until then, deploys work and no mail is sent.

### 3. Set the sender and link host

`config/deploy.yml` already sets `AWS_REGION` and `APP_HOST`. Set
`MAILER_FROM` to an address on `<sending-domain>`, and change `APP_HOST` to
the real public host. The two can differ; the sending domain does not have to
serve the app.

```yaml
    APP_HOST: bookings.<domain>
    MAILER_FROM: bookings@mail.<domain>
```

`MAILER_FROM` is not secret, but it must be a verified identity. The fallback
`bookings@example.com` is deliberately unverifiable, so a missing value fails
at send time instead of sending from the wrong address.

Optionally create a configuration set for bounce and complaint event
destinations and set `SES_CONFIGURATION_SET`. The app does not yet have an SNS
webhook, so events currently have to be watched in the SES console or through
an email subscription on the SNS topic.

### 4. Leave the sandbox

New accounts can send only to verified addresses and the mailbox simulator,
200 recipients per day at one per second. Request production access in the SES
console. Describe transactional booking email, the expected volume (tens per
week), and how bounces are handled. Approval can take a day or more.

### 5. Verify

```sh
bin/rails ses:check
MAIL_DELIVERY=ses_v2 bin/rails 'ses:send[you@example.com]'
MAIL_DELIVERY=ses_v2 bin/rails 'ses:queue[you@example.com]'
```

`ses:check` prints the delivery method, region, sender and link host without
secrets. `ses:send` prints the SES message id. `ses:queue` enqueues the job and
prints its id and the queue adapter; inspect `solid_queue_jobs` or the logs to
confirm pickup. Development defaults to `:smtp` to localhost, so
`MAIL_DELIVERY=ses_v2` is what selects the real transport there. Both delivery
tasks refuse to run unless the delivery method is `:ses_v2` and delivery errors
are raised, so a swallowed send cannot read as success. Run the same commands
in the container:

```sh
kamal app exec --interactive --reuse "bin/rails ses:check"
kamal app exec --interactive --reuse "bin/rails 'ses:send[you@example.com]'"
```

A returned message id means SES accepted the message, not that it was
delivered. Check the inbox, and check the SES console for bounces. To test the
failure paths without hurting reputation, send to
`bounce@simulator.amazonses.com` and `complaint@simulator.amazonses.com`.
The simulator works in the sandbox and does not affect quotas or metrics.

Cost is $0.10 per 1,000 outbound emails plus $0.12 per GB of attachments.
Tens of bookings per week is under a dollar per month.

## Secrets

`config/deploy.yml` reads secrets from `.kamal/secrets`. That file is gitignored, so create it on every machine that deploys.

| Secret | Used by | Value |
|---|---|---|
| `KAMAL_REGISTRY_PASSWORD` | Registry login | Docker Hub access token for `metamorfoso`. |
| `RAILS_MASTER_KEY` | App | Contents of `config/master.key`. |
| `MEMBER_BOOKING_CREDENTIAL` | App | Shared code members use to unlock member booking. |
| `BR_BOOKINGS_DATABASE_PASSWORD` | App | Password for the `br_bookings` Postgres role. |
| `POSTGRES_PASSWORD` | Database accessory | Password for the same Postgres role. Keep it equal to `BR_BOOKINGS_DATABASE_PASSWORD`. |
| `AWS_ACCESS_KEY_ID` | App, email | SES IAM access key. Optional until email is enabled. |
| `AWS_SECRET_ACCESS_KEY` | App, email | SES IAM secret. Optional until email is enabled. |

The app connects to `br-bookings-db` because the deploy config sets `DB_HOST` to that name. The two password values must match because both configure the `br_bookings` role. Changing them after the first boot does not change the password stored in Postgres.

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
