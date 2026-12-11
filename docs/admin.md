# Admin access

The admin surface is at `/admin`. It uses a normal email and password
session, not the shared member credential.

There is no seeded admin. A password in the repository would be a
credential leak and would return on every fresh environment, so the first
account is created with a rake task. The task is idempotent: running it
again for the same email updates the name and password.

The password must be at least 12 characters. A session lasts 12 hours.

## Local development

The env form is the least error-prone, because it avoids square brackets
on the command line:

```bash
ADMIN_EMAIL='you@example.com' \
ADMIN_NAME='Your Name' \
ADMIN_PASSWORD='at least twelve characters' \
bin/rails admin:bootstrap
```

Sign in at <http://localhost:3000/admin>.

The bracket form still works if you prefer it:

```bash
ADMIN_PASSWORD='at least twelve characters' \
  bin/rails 'admin:create[you@example.com,Your Name]'
```

To generate a password instead of choosing one:

```bash
ADMIN_PASSWORD="$(openssl rand -hex 16)"
printf 'Admin password: %s\n' "$ADMIN_PASSWORD"

ADMIN_EMAIL='you@example.com' \
ADMIN_NAME='Your Name' \
ADMIN_PASSWORD="$ADMIN_PASSWORD" \
bin/rails admin:bootstrap
```

## Deployed environment

The rake task must exist in the running image, so deploy this code first.
Then run the task inside the app container:

```bash
kamal deploy

kamal app exec --reuse --primary "bin/rails admin:bootstrap" -e ADMIN_EMAIL:'you@example.com' ADMIN_NAME:'Your Name' ADMIN_PASSWORD:'at least twelve characters'
```

Sign in at <https://45.63.28.238.sslip.io/admin>.

The command goes before `-e`, and one `-e` carries every pair. Kamal's `-e`
is a hash option, and Thor keeps consuming later arguments that contain a
colon. A rake task name like `admin:bootstrap` contains one, so putting the
task after `-e` leaves `exec` with no command. Repeating `-e` is also wrong
here; only the last one survives.

To keep the password out of your shell history, use the interactive form:

```bash
kamal app exec --interactive --reuse "bash"

# Inside the container:
read -s ADMIN_PASSWORD && export ADMIN_PASSWORD
export ADMIN_EMAIL='you@example.com'
export ADMIN_NAME='Your Name'
bin/rails admin:bootstrap
```

## Reset a password

Local:

```bash
ADMIN_EMAIL='you@example.com' \
ADMIN_PASSWORD='at least twelve characters' \
bin/rails admin:set_password
```

Remote:

```bash
kamal app exec --reuse --primary "bin/rails admin:set_password" -e ADMIN_EMAIL:'you@example.com' ADMIN_PASSWORD:'at least twelve characters'
```

The bracket form also works: `admin:set_password[email]`.

## Two-factor authentication

Admin sign-in can require a TOTP code from an authenticator app. The feature
ships off, so it can be tested and enrolled before anyone depends on it.

1. Sign in as each admin, open **Security** in the top right, and follow
   **Set up two-factor authentication**. Save the recovery codes shown once.
2. Check who is enrolled:

   ```bash
   bin/rails admin:mfa_status
   ```

   Remote:

   ```bash
   kamal app exec --reuse --primary "bin/rails admin:mfa_status"
   ```

3. Set `ADMIN_MFA_ENABLED: "true"` under `env.clear` in `config/deploy.yml`
   and redeploy.

From then on, a correct password only opens a five-minute window for the code.
An admin who has not enrolled is walked through setup at their next sign-in,
so everyone must keep an authenticator app available before the flag is turned
on. Turning the flag back to `"false"` makes the next sign-in password-only
again; enrollments are kept.

Each recovery code works once. An admin who loses both the app and the codes
can be reset from a shell on the server. Clearing the factor lets them sign in
with their password and enroll again:

```bash
bin/rails 'admin:reset_mfa[email]'
```

## Demo accounts

A demo account on a publicly reachable deployment is an open door. Use one
only for a short demonstration, and use a generated password rather than a
memorable one.

```bash
DEMO_PASSWORD="$(openssl rand -hex 16)"
printf 'Demo password: %s\n' "$DEMO_PASSWORD"

kamal app exec --reuse --primary "bin/rails admin:bootstrap" -e ADMIN_EMAIL:'demo@example.com' ADMIN_NAME:'Demo Admin' ADMIN_PASSWORD:"$DEMO_PASSWORD"
```

Deactivate it when the demonstration ends:

```bash
kamal app exec --reuse --primary "bin/rails runner 'AdminUser.find_by(email: \"demo@example.com\")&.update!(active: false)'"
```

Do not delete an admin who appears in the booking audit trail. Deactivate
the account instead.

## Current product scope

Whole-lodge bookings are turned off in every policy in the current slice.
The admin can manage per-bed bookings, closures, lodges, beds, policies,
rate tables, and prices. Whole-lodge approval returns in a later slice.
