# Nutrition and app.robur.fit

Nutrition presets contain user-entered serving values: energy, protein,
carbohydrate, fat, creatine and ingredient notes. Nutrition writing is a separate,
explicit Health permission. Each quick-add creates a new Health food correlation
with its supported nutrient samples. Creatine and ingredient notes use custom
food metadata; creatine is not falsely mapped to a Health nutrient. Presets are
bounded, device-only keychain items shared with that device's widget. Siri and
widget writes check nutrient permissions and report success only after Health
accepts the entry. Health entries are not copied into Robur's server database.

The web configures a recipe and opens a review in the Apple app. A URL never
writes Health data automatically. iPhone/iPad and Watch use the same editor and
serving model. Paired iPhone/Watch exchange bounded preset snapshots, using the
latest modification timestamp. Preset synchronization does not transmit logged
Health observations. Independently installed iPads have their own preset store.

The unified widget's Actions mode exposes nutrition logging, preset cycling and
workout start/pause/resume links. Workout controls open the app's existing
recorder; no second recording service runs in the widget. Watch interactive
buttons need watchOS 11; older widget families open the app for controls.

## Hosting

The existing London Cloud Run API/web, separate Robur Keycloak service and
PostgreSQL 17 instance remain the data/compute backend. The user approved a
$50/month planning ceiling on 10 December 2026 for the new HTTPS frontend.
The global external managed load balancer uses serverless NEG `robur-app-neg`,
managed certificate `robur-app-cert`, TLS 1.2+ modern policy and static address
`136.69.11.210`. GoDaddy A record `app` points there. Only HTTPS port 443 is
provisioned. These resources are imported into the existing Cloud Run Terraform
state, not left as unmanaged CLI resources. Budget alerts do not cap charges.

The API recognizes exactly the old service origin and app.robur.fit for managed
login callbacks, preserving existing clients without trusting arbitrary Host
headers. The Robur login theme ships in the pinned identity image. Keycloak
registration, MFA and sessions retain their existing account behavior.

## Operator-provided login settings

GitHub production environment secrets (never send private keys in chat):

- Google broker: KEYCLOAK_GOOGLE_CLIENT_SECRET.
- Apple broker: KEYCLOAK_APPLE_CLIENT_ID (Services ID), KEYCLOAK_APPLE_TEAM_ID,
  KEYCLOAK_APPLE_KEY_ID, KEYCLOAK_APPLE_PRIVATE_KEY.
- Email verification/password recovery: KEYCLOAK_SMTP_HOST, KEYCLOAK_SMTP_PORT,
  KEYCLOAK_SMTP_FROM, KEYCLOAK_SMTP_USER, KEYCLOAK_SMTP_PASSWORD.

Apple's registered web return URL is
https://robur-identity-112122569407.europe-west2.run.app/realms/robur/broker/apple/endpoint.
The Google OAuth client must allow that same origin with the broker/google/endpoint
path. Enable providers only with their complete settings; SMTP availability is
verified separately from having credentials configured.

## Daily briefing

Deferred at the user's request on 11 December 2026. Its controls are hidden,
new subscriptions are rejected, Cloud Scheduler is paused and the worker delivery
flag is off. Retained schema and dormant resources allow a later opt-in release
without deleting account data. Brevo SMTP IP authorization must be resolved first;
this also affects Keycloak email verification and password recovery.

Account settings on web, iPhone and iPad provide a daily email opt-in and preview.
Sign in again after deployment to capture the verified email from the signed
identity claims. The address cannot be supplied in the preference request.
Changing it through identity sign-in disables the previous opt-in. Save the
account timezone before enabling delivery at 08:00 local time.

Cloud Scheduler starts a bounded London job every quarter-hour. The worker
delivers during the local 08:00 hour, accounting for DST and quarter-hour zones.
A unique account/local-date claim prevents concurrent or repeated job executions
from sending twice. Uncertain SMTP failures are recorded without automatic retries.
Emails include plans, compact shared training and recovery observations, sync
freshness, dashboard links and an unsubscribe link. Revoked Health consent excludes
Health observations. Account data deletion cascades to email settings, delivery
history and unsubscribe tokens. Credentials and message bodies are never logged.

SMTP credentials reuse the production environment settings, transferred to a
private Secret Manager version. Only the delivery job can read that SMTP secret.
Deployment verifies STARTTLS authentication without sending an email. Receiving a
message and its inbox placement still require a real opted-in delivery.
