# SES prototype plan

**Status:** the transport is implemented. The remaining work is AWS and DNS:
domain verification, the IAM key, the sandbox exit, and setting
`MAILER_FROM` and `APP_HOST`. Those steps live in
[`docs/deployment.md`](../docs/deployment.md#email-amazon-ses).

**Goal:** prove that Amazon SES can deliver this app's transactional email
through the existing ActionMailer and Solid Queue seam, from the real container,
with passable authentication and visible failures, before the `BookingMailer`
slice is built.

The probe described below shipped as `OpsMailer` and the `ses:*` rake tasks
instead of throwaway files, because it stays useful for verifying a deploy or
an SES change. It sends no booking data and no token.

This is a prototype branch. The probe mailer, rake tasks and test config are
throwaway. Only the gem, delivery config and credentials survive into the real
slice.

---

## What the prototype must settle

| # | Decision | Why it needs evidence |
|---|---|---|
| D1 | SESv2 API (`:ses_v2`) or SES SMTP (`:smtp`) | The API path is the default. Prove it works from inside the container before committing to it. SMTP is the fallback if the API path is blocked or the gem misbehaves. |
| D2 | Which identity: a verified address now, a domain before launch | An address identity gets the pipe working in minutes. It cannot send to arbitrary recipients until the account leaves the sandbox, and it cannot be the production sender. |
| D3 | Region `ap-southeast-2` | The VPS is in Sydney (`45.63.28.238` resolves to Vultr Sydney). Same-region sending keeps the API round trip short and the data in AU. SES identities and configuration sets are regional, so this is hard to change later. |
| D4 | Can the account leave the sandbox in time | Sandbox is 200 recipients per 24 h at 1 per second, and only verified recipients. Production access is a support request that can be refused. This is the schedule risk, not the code. |
| D5 | How a hard bounce and a complaint become visible | SES reports both through SNS or CloudWatch. The app has no SNS webhook. Without one, a bounce is silent and the account can be paused for reputation damage. |

Out of scope for the prototype: the ten email templates (domain §8), styling,
unsubscribe handling, inbound mail, DMARC aggregate reporting.

---

## Prerequisites (no code, start here)

A domain is required before launch, not before the plumbing prototype.

- [ ] **For the prototype: one email address you can receive at.** Verify it as
      an SES email identity (SES emails a confirmation link). Use it as both
      the From address and, because the sandbox requires it, the recipient.
      Sending to the mailbox simulator needs no verified recipient at all.
- [ ] **For launch: a real domain you control.** `45.63.28.238.sslip.io` is
      derived from an IP and cannot be the sender identity. It can still be
      the link host in a probe because it already serves valid TLS. The domain
      should replace `config/environments/production.rb:62`
      `default_url_options.host`, because every booking email carries a
      bearer-token link.
- [ ] AWS account with MFA and a $5 budget alert. At tens of bookings per week
      the bill is cents; the alert catches a runaway loop.
- [ ] Region set to `ap-southeast-2` (Sydney) in the SES console.
- [ ] For launch, verify the **domain**: three DKIM CNAMEs, a custom MAIL FROM
      subdomain (`mail.<domain>` MX plus an SPF TXT for `amazonses.com`), and
      a DMARC record at `_dmarc.<domain>`. Verifying a subdomain such as
      `bookings.<domain>` keeps the apex untouched and is enough.
- [ ] IAM user `br-bookings-ses`, no console access, one access key. Inline
      policy limited to the identity ARN (`identity/<domain>` in production,
      `identity/<verified-address>` in the probe):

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

      Do not use root keys and do not grant `ses:*`.
- [ ] Request production access (sandbox exit). Say transactional booking
      email, tens per week, bounce and complaint handling described, no
      marketing. Do this before writing code; approval can take 24 hours or
      longer.
- [ ] Put `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` in `.kamal/secrets`
      and add both to the `secret:` list in `config/deploy.yml`. The SDK reads
      them from the environment. Never commit them.

### Running the probe without a domain

An SES identity can be a single address, so the plumbing prototype needs no
domain. Verify one address you already own, send from it to itself and to the
mailbox simulator, and the following are all testable:

- the gem pair loads under Rails 8.1;
- `:ses_v2` authenticates from your laptop and from the container;
- `deliver_later` runs through Solid Queue and the job reaches `finished`;
- a rejected send raises and the job is marked failed instead of vanishing;
- latency and queue polling are measurable;
- success and bounce events work through the simulator.

Three things stay untestable without a domain, and they are the ones that decide
whether booking mail reaches members:

- SPF, DKIM and DMARC alignment on a real inbox;
- inbox versus spam placement at Gmail, Outlook and the club's member domains;
- sending to unverified recipients after sandbox exit (an address identity can
  send, but consumer domains like Gmail publish `p=reject`, so it will not
  align and may be rejected).

So the honest split is: address-only proves the pipe, a domain proves delivery.
If you already have any domain, even a personal one, verify a subdomain and run
the full matrix. If not, run the address-only probe now and treat the domain as
a launch gate rather than a prototype gate.

---

## Prototype branch

Branch `t3/ses-prototype`, throwaway. Nothing below is meant to merge except the
two config lines marked **durable**.

- [ ] **Gemfile** — `gem "aws-sdk-rails", "~> 5"` and
      `gem "aws-actionmailer-ses", "~> 1"`. The second supplies the `:ses` and
      `:ses_v2` delivery methods; the first wires Rails credentials and the
      Rails logger into the SDK.
- [ ] **Production config (durable)** —

      ```ruby
      config.action_mailer.delivery_method = :ses_v2
      config.action_mailer.ses_v2_settings = { region: "ap-southeast-2" }
      config.action_mailer.raise_delivery_errors = true
      config.action_mailer.default_url_options = {
        host: ENV.fetch("APP_HOST"), protocol: "https"
      }
      ```

      `raise_delivery_errors = true` is the point of the prototype: a rejected
      send must raise, not vanish, so Solid Queue records it and the job can
      retry or be inspected.
- [ ] **Development config** — leave `:smtp` alone. Send test mail through the
      production code path with `RAILS_ENV=production` in a console, or through
      `kamal app exec`, so the prototype measures the deployed configuration
      rather than a local one.
- [ ] **Probe mailer** — `app/mailers/probe_mailer.rb` with one action,
      `ping(to:)`, subject "SES probe <timestamp>", plain text plus a link back
      to `default_url_options`. No layout, no styling.
- [ ] **Rake tasks** — `lib/tasks/ses_prototype.rake`:
      - `ses:probe[to]` sends synchronously and prints the SES message id.
      - `ses:later[to]` sends with `deliver_later` and prints the job id.
      - `ses:simulator[kind,to]` sends to `success`, `bounce` or `complaint`
        at `@simulator.amazonses.com`. These addresses do not hurt sender
        reputation.
- [ ] **Job logging (durable)** — `config.active_job.log_arguments = false` in
      `config/application.rb`. The real mailer will carry the raw confirmation
      token, and ActiveJob logs serialized arguments at info by default.

---

## Verification

Run in this order. Each line is a pass predicate, not a "looks fine".

| # | Check | How | Passes when |
|---|---|---|---|
| 1 | API auth works locally | `bin/rails 'ses:probe[you@example.com]'` | Prints a message id. With an address identity, use the verified address or a simulator address |
| 2 | Same works in the container | `kamal app exec --interactive --reuse "bin/rails 'ses:probe[you@example.com]'"` | Same, with no credential or egress error |
| 3 | Authentication aligns **(domain only)** | Open the Gmail message, "Show original" | SPF pass, DKIM pass, DMARC pass, `mailed-by`/`signed-by` match the From domain |
| 4 | Queue path works | `ses:later[to]`, then inspect `solid_queue_jobs` | Job reaches `finished`; mail arrives; no duplicate |
| 5 | Bounce is visible | `ses:simulator[bounce,to]` with an SNS topic and an email subscription | Bounce in the inbox within a minute; SES dashboard shows the bounce |
| 6 | Failure raises cleanly | Send from an unverified identity | `MessageRejected` or `AccessDenied` surfaces; job is failed, not silently dropped |
| 7 | Latency is measured | Compare enqueue time with receipt time | Record the number. Expect 1 s of Solid Queue polling plus 1-3 s of SES |
| 8 | Nothing sensitive is logged | `kamal app logs \| grep` for the key and the body | No access key, no message body, no token |
| 9 | Inbox placement **(domain only)** | Send to Gmail, Outlook, Yahoo, Fastmail | Record inbox vs spam for each; anything in spam blocks launch |

Check 5 needs one AWS-side piece: a configuration set with an SNS event
destination for `BOUNCE` and `COMPLAINT`, and an email subscription to the
admin address. That is console work, not app code. Do not build the webhook in
this prototype.

---

## Record, decide, then build

The path decision is made and implemented: **SESv2 API**, same-region
`ap-southeast-2`, domain identity, `deliver_later` on Solid Queue, with the
retrying `MailDeliveryJob`.

- [ ] Run the verification matrix once DNS and the IAM key exist, and record
      message ids, latency, auth results, inbox-vs-spam per provider, and
      bounce visibility in `docs/deployment.md`.
- [x] Implement the transport, the `ses:*` tasks and `OpsMailer`. The probe is
      kept as a deploy check; it carries no booking data.
- [ ] Build the real slice through the Feature playbook: `BookingMailer` with
      the ten methods in domain §8, templates, previews, mailer tests against
      the existing `:test` delivery method, and call sites in the services.
- [ ] Decide the bounce policy: whether an SNS webhook flags the booking
      (domain §11.18 item 4) or the SES console and an email subscription are
      enough for launch.

---

## Costs, as of 2026-12

À la carte SES pricing is $0.10 per 1,000 outbound emails and $0.12 per GB of
attachment data. Tens of bookings per week with two or three emails each is
under a dollar per month. No dedicated IP: at this volume the shared pool is
correct, and a dedicated IP carries a monthly fee and a warm-up obligation.

The cost advantage over Postmark's monthly minimum is real. The price is the
operational work in the prerequisites: domain DNS, IAM, sandbox exit, and
bounce handling. If the sandbox request is refused or drags past launch, fall
back to a provider with a web dashboard and no sandbox. The code change is one
delivery-method line plus a gem, which is the reason to keep this seam thin.

## What stays unproven until it runs

- Sandbox exit timing and approval.
- Real inbox placement at the club's recipients, including any `.nz` or
  corporate domains with strict DMARC.
- Whether the SNS bounce path is enough without a webhook, or whether a bounce
  handler is required before launch.
- The raw-token-in-ActiveJob question. `deliver_later` serializes the token into
  the job payload, which lands in Postgres. The prototype does not send a
  token, so it cannot settle this. The real slice must: pass the token with
  `log_arguments = false` and short job retention, or mint it inside the job.
