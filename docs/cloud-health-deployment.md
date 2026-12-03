# Prepared private health cloud

The user resumed low-cost Google deployment on 11 November 2026. The active
platform is Cloud Run + Cloud SQL in **`robur-505508`**, with no resources
provisioned in Claritas. The live HTTPS origin is:

**https://robur-health-ydne76eqcq-nw.a.run.app**

The database migration and runtime readiness checks passed. Google Auth Platform
uses a dedicated Robur Web client with this JavaScript origin. The public
example is synthetic; real Health data requires an authenticated account and
explicit upload consent. Managed accounts are described in the 1.11 section below.

## Deployment choice and budget

Legacy regional GKE is unused. Its Terraform and Kubernetes manifests remain
separate and must not be applied within the $25/month ceiling. Repository and
production `GCP_DEPLOYMENTS_ENABLED` gates stay false to prevent those legacy
workflows from provisioning a cluster. Cloud changes on `main` deploy through `cloud-run-deploy.yml`, controlled by
`GCP_HEALTH_DEPLOYMENTS_ENABLED=true`. Pull requests validate only. The separate
legacy deployment gates remain false.

The small-beta profile uses one Cloud Run service for both web and API, a separate
Robur Keycloak service, and one Cloud SQL PostgreSQL instance. All stay in `europe-west2`.
The infrastructure is separate from the legacy GKE state:

| Item | Configuration | Planning allowance, USD/month |
| --- | --- | ---: |
| PostgreSQL compute | `db-f1-micro`, single zone, PostgreSQL 17 | $8–12 |
| Database storage | Fixed 10GB SSD; automatic growth disabled | $2–3 |
| Backups | Seven daily backups; no PITR/continuous WAL archive | $1–2 |
| Cloud Run, registry, secrets and light beta traffic | Request billing, minimum zero, maximum one instance | $0–3 |
| Estimated small-beta total | No GKE fee, load balancer, NAT or VPC connector | **$11–20** |

These initial allowances predate the dedicated identity service added in 1.11.
Identity adds request-billed compute and some storage on the same SQL instance;
review actual charges after use against the $25 planning ceiling. The identity
service scales from zero to one instance, with 1 CPU/1GiB for Keycloak and
0.1 CPU/128MiB for its connection proxy. Cold starts can delay the first sign-in.

These are conservative planning allowances, not a Google price quote or a hard
billing cap. Cloud Run and egress charges depend on use, and free-tier credits
are shared by billing account. The billing account uses SEK, so an intentionally early 200 SEK/month project
budget alerts at 50%, 80% and 100% (configured as `billing_currency="SEK"`,
`monthly_budget_usd=25`, conservative alert conversion of 8 SEK/USD); budget alerts do not stop spending. The resource settings bound instance
count and disk size, but do not promise a fixed total under arbitrary traffic.
Review billing after initial use before increasing ingestion volume.

Primary pricing references: [GKE](https://cloud.google.com/kubernetes-engine/pricing),
[Cloud SQL](https://cloud.google.com/sql/pricing), and
[Cloud Run](https://cloud.google.com/run/pricing).

`db-f1-micro` has shared CPU and no Cloud SQL SLA. A single-zone beta can have
downtime during maintenance/failure. The fixed disk avoids silent storage-cost
growth; its 80% utilization alert creates a Cloud Monitoring incident. Assign an
operator notification channel to that policy in Cloud Monitoring. At capacity,
sync can fail and must retry after space is recovered or reviewed expansion is
approved. The native device remains the HealthKit source and must retain its
unsent data.

## Security and retention

- The web and API share Google's managed HTTPS `run.app` origin. Custom-domain
  load balancing and DNS are not prerequisites and are not provisioned here.
- Cloud SQL has no authorized client networks. The Cloud Run integration uses
  the Cloud SQL Auth Proxy with IAM authorization and automatic encrypted
  connections. A public SQL IPv4 endpoint without authorized networks is not a
  publicly usable database login. See Google's
  [Cloud SQL connection guidance](https://docs.cloud.google.com/sql/docs/postgres/connect-run).
- The runtime service account can connect to this project's Cloud SQL service
  and read only the runtime connection secret. It cannot read the separate
  administrator/migration connection secret.
- Migrations run under a separate service account and database administrator.
  They remove Cloud SQL's default `cloudsqlsuperuser` membership and role/database
  creation privileges from the `robur_app` runtime login, then grant application
  DML permissions. Schema migration history is not an application-write surface.
- The HTTP service remains IAM-private until that migration succeeds. Its
  eventual public website does not make health endpoints public: the API verifies
  each account/device and scopes records to that owner.
- Database and daily backups remain in London. Cloud SQL encryption at rest is
  provided by Google. Health retention is controlled by the account's consent and
  deletion endpoints. Deleted records can remain in the seven retained daily
  backups until they expire; restoring a backup requires reapplying deletion
  requests before reopening service.
- Terraform state and Secret Manager contain database credentials. State belongs
  in the existing access-controlled GCS state bucket; do not upload state, `.env`,
  keys or local `.tfvars` into source builds or artifacts. `.gcloudignore` excludes
  those files. Neither application logs nor deployment summaries should contain
  health payloads or credentials.

## Reviewed initial rollout

Deploy only after the Cloud Run platform choice and budget are accepted. The
commands below do not apply the old GKE configuration.

1. Initialize the isolated state and prepare a private variable file outside git:

   ```bash
   terraform -chdir=infra/gcp/cloud-run init \
     -backend-config=bucket=robur-tf-state-robur-505508
   ```

   Use `terraform.tfvars.example` for its fields. Select the combined API/web
   immutable commit image; keep `enable_public_service = false`. An empty Google
   web client ID leaves sign-in fail closed until the one-time account setup below.

2. Bootstrap only the APIs and bounded build identity/source bucket, review the
   targeted plan, and apply that plan. Targeted bootstrap is used once because
   Cloud Run requires a real application image at creation:

   ```bash
   terraform -chdir=infra/gcp/cloud-run plan -out=bootstrap.tfplan \
     -target=google_project_service.required \
     -target=google_storage_bucket.build_source \
     -target=google_service_account.build \
     -target=google_storage_bucket_iam_member.build_source \
     -target=google_project_iam_member.build_logs \
     -target=google_artifact_registry_repository_iam_member.build_images
   terraform -chdir=infra/gcp/cloud-run apply bootstrap.tfplan
   ```

3. Build the combined image using Cloud Build (no local Docker daemon needed):

   ```bash
   gcloud builds submit --project robur-505508 --region europe-west2 \
     --config infra/cloudbuild-health.yaml \
     --service-account projects/robur-505508/serviceAccounts/robur-health-build@robur-505508.iam.gserviceaccount.com \
     --gcs-source-staging-dir gs://robur-505508-robur-build-source/sources \
     --substitutions _IMAGE=europe-west2-docker.pkg.dev/robur-505508/robur-app/robur-api:COMMIT_SHA .
   ```

4. Review the complete new-profile plan and apply it with the built image. It
   creates a dedicated database, the private HTTP service, migration job and cost
   controls. Do not use `-target` for this complete deployment.
5. Run `gcloud run jobs execute robur-health-migrate --project robur-505508
   --region europe-west2 --wait`. Check its success, readiness and runtime-role
   privileges without exposing credentials.
6. Set `enable_public_service = true`, review/apply the small IAM change, and
   verify HTTPS health checks plus an unauthenticated health-data request returning
   `401`. Confirm the API never serves a cross-account or demo health dataset.
7. Configure Google sign-in and finish the browser/device consent flow below.

## Google account setup

The deployment cannot invent a Google OAuth web client. In the Robur project's
Google Auth Platform, create or reuse a **Web application** client and add the
deployed HTTPS service URL as an authorized JavaScript origin. Configure the
OAuth consent screen and approved test users for the beta. Only `openid`, profile
and email are used for account identity; HealthKit permission is granted on the
device separately. Do not reuse another app's OAuth client or change its origins.

Set the public client ID in Terraform's `google_web_client_id` and GitHub's
release configuration `GOOGLE_WEB_CLIENT_ID` (if a future deployment workflow uses it); no OAuth client secret belongs in the
browser or iOS app. Verify that API sign-in accepts tokens for this exact client
and rejects different audiences. Pair the native app through the web account's
one-time code, choose data categories, and explicitly enable sync. Health data
must remain local before that choice.

## GitHub Actions delivery

`cloud-run-deploy.yml` is the release path for web, API, database migrations and
this Terraform infrastructure. Relevant pushes to `main` deploy automatically;
manual dispatch redeploys `main`. Pull requests run credential-free validation.
The workflow serializes releases without cancelling a migration in progress.

1. Type checks, tests, production builds, Terraform validation and budget-boundary
   tests pass before cloud credentials are issued.
2. GitHub OIDC impersonates the existing Robur Terraform identity. The provider
   accepts only `eojgroup/robur` on `refs/heads/main`. No long-lived service-account
   key is stored. Production environment variables supply the billing account,
   OAuth public client ID, state bucket and identity-provider identifiers.
3. The workflow initializes the existing `cloud-run/state` backend and verifies
   a complete preflight plan. Docker builds on the GitHub runner and pushes the
   tested image to Robur Artifact Registry, pinned by digest.
4. A complete release plan is checked for the exact Robur project, forbidden
   deletions/replacements, and the approved database/service envelope. The
   migration job is updated first with a targeted, checked plan. Migrations run
   under their separate identity before the new application serves requests.
5. A fresh complete plan is checked and applied, then the workflow verifies
   HTTPS, database readiness, the configured OAuth ID and rejection of anonymous
   and forged credentials. Temporary synthetic PostgreSQL fixtures verify
   consent, pairing, idempotency, owner isolation and cascading deletion.
6. Temporary test jobs and private plan files are removed. Plans/state/credentials
   are never uploaded as artifacts. The Actions summary records the source
   commit and deployed URL. `.dockerignore`/`.gcloudignore` exclude credentials.

The one-time OIDC/permission bootstrap enables GitHub to take over the existing
resources; regular application and infrastructure deployments run in Actions.
The dedicated project budget role grants no billing-account access. The source
Cloud Build recipe remains available for disaster recovery, not routine releases.
Initial provisioning instructions above document the bootstrap already completed.

Native 1.9.0 enables opt-in Cloud sync with the deployed origin. Sign in to the
web dashboard, choose Connect device, then enter the one-use code in Robur →
Settings → Cloud sync, review categories, and upload. Apple builds and TestFlight
releases continue through `apple-build.yml`.

The user verified Google browser sign-in successfully on 11 November 2026.
For future OAuth changes, test interactively with an approved Google account;
CLI login does not provide a browser session. The service verifies issuer,
audience, expiry, signature and verified-email claims. No client secret is used
in the website or native app. No real Health data is uploaded during deployment.

The Terraform provider explicitly charges quota to `robur-505508`, including the
billing-budget API. The billing currency must match the billing account. Google
requires this even when the planning ceiling is expressed in USD. Public website
access does not grant unauthenticated access to private Health routes.

Cloud Run reserves some URL paths ending in `z`; external checks use
`/api/status/live` and `/api/status/ready`. Legacy Kubernetes aliases remain.
See [Google known issues](https://docs.cloud.google.com/run/docs/known-issues#reserved-url-paths).

## Account sync and Apple sign-in (1.10)

Training plans and optional workout reviews now use `/api/account/events` rather
than the HealthKit upload API. Account edits have stable IDs, edit timestamps,
a durable Apple-client outbox and deletion tombstones. Newer edits win; equal-time
conflicts resolve deterministically. Linked Calendar/Reminders identifiers stay
on their originating device. Other calendars' events never enter account sync.
The web refreshes while visible and on focus; Apple clients retry every 30 seconds
while foregrounded. This is foreground sync, not push/background delivery.

The Account tab supports Google browser authentication and native Sign in with
Apple. Link an Apple ID from the existing Google account before using Apple on a
second device to keep one history. Accounts are never merged by matching email.
Apple tokens are signature/audience/issuer/expiry/nonce verified; challenges are
single-use and expire after ten minutes. Native credentials remain in Keychain.
The Watch inherits its paired phone's account context and existing review sync.

Health uploads retain separate consent. The optional automatic Health setting
uploads recent summaries while foregrounded. Manual upload backfills all approved
history and optional observations. Another Apple device can read the latest year
of uploaded summaries without granting access to its own HealthKit store. Cloud
summaries fill gaps in local records; they are never written into Apple Health.

### Apple web configuration

The release provisions the primary iOS App ID's Sign in with Apple capability and
regenerates its distribution profile if needed. Web sign-in additionally requires
an Apple Developer **Services ID**, grouped with `com.eojgroup.robur`:

- Domain: `robur-health-ydne76eqcq-nw.a.run.app`
- Return URL: `https://robur-health-ydne76eqcq-nw.a.run.app/auth/apple/callback`
- Set production environment variable `APPLE_WEB_CLIENT_ID` to that Services ID.

The cloud workflow forwards it to Terraform and the API. Until configured, the
web hides the Apple button; Google remains available. Native Apple sign-in uses
the bundle identifier and does not depend on the web Services ID. No Apple client
secret is shipped to a browser or device. See [Apple's web configuration guide](https://developer.apple.com/help/account/capabilities/configure-sign-in-with-apple-for-the-web).

Validate Google and Apple on phone/tablet/web, explicit identity linking, offline
plan edits/deletions, review consent changes, account deletion, and signed-out
isolation. Device crashes require physical-device validation; no submitted Apple
crash feedback was available on 30 November 2026.

## Dedicated managed accounts and shared timeline (1.11)

Robur runs its **own Keycloak server**, separate from Claritas:

- Identity service: `https://robur-identity-112122569407.europe-west2.run.app`
- Issuer: `https://robur-identity-112122569407.europe-west2.run.app/realms/robur`
- Account console: `https://robur-identity-112122569407.europe-west2.run.app/realms/robur/account/`
- Database/login: `robur_identity` on the existing `robur-health-sql` instance.
  The Health and identity runtime roles cannot connect to each other's database.

The pinned, optimized container includes the Apple identity extension used by the
Claritas implementation. Registration, password sign-in, profile management,
two-step security and device/session revocation are available through the Robur
account UI and Keycloak account console. Email verification and password recovery
require SMTP configuration; until configured, registration uses a username and
password, email is not trusted and password recovery is disabled.

All devices use the same authorization-code flow with S256 PKCE. The server
verifies issuer, audience, signature, nonce, state and expiry. Web credentials use
Secure HttpOnly SameSite cookies; native clients use a one-use, verifier-bound
handoff and keep the resulting revocable credential in Keychain. Tokens never
appear in native callback URLs. Managed credentials expire after 30 days.
Keycloak backchannel logout revokes the associated Robur sessions. The separate
Connected devices list can revoke individual devices or all Robur credentials.

Existing Google/Apple accounts should first sign in with their existing method,
then choose **Account → Link managed Robur account**. Linking requires proof of
the existing account and interactive identity authentication. Accounts are never
merged by email. A managed identity already attached to another Robur owner is
rejected. Local unsynced data cannot be silently moved to another account.
Health sharing remains a separate choice; training plans sync without enabling
Health uploads. Cloud dataset deletion removes Health records, plans, reviews,
profile, application identity links and device credentials. It does not remove
the separate Keycloak identity; support handles complete identity deletion.

### Provider and email setup

Set these credentials directly in the GitHub **production** environment.
The release bootstrap preserves existing realm users/settings and enables only
providers whose complete configuration is supplied. Existing direct Google and
native Apple sign-in remain available during migration.

| Integration | Production secrets | Provider configuration |
| --- | --- | --- |
| Google broker | `KEYCLOAK_GOOGLE_CLIENT_SECRET` | Use Robur's existing `GOOGLE_WEB_CLIENT_ID`; add the Google callback below. |
| Apple broker | `KEYCLOAK_APPLE_CLIENT_ID`, `KEYCLOAK_APPLE_TEAM_ID`, `KEYCLOAK_APPLE_KEY_ID`, `KEYCLOAK_APPLE_PRIVATE_KEY` | Services ID grouped with `com.eojgroup.robur`; private key is the full `.p8` text. |
| Verified email/recovery | `KEYCLOAK_SMTP_HOST`, `KEYCLOAK_SMTP_PORT`, `KEYCLOAK_SMTP_FROM`, `KEYCLOAK_SMTP_USER`, `KEYCLOAK_SMTP_PASSWORD` | Authenticated STARTTLS mail server. All fields are required. |

Google authorized redirect:
`https://robur-identity-112122569407.europe-west2.run.app/realms/robur/broker/google/endpoint`

Apple domain: `robur-identity-112122569407.europe-west2.run.app`

Apple return URL:
`https://robur-identity-112122569407.europe-west2.run.app/realms/robur/broker/apple/endpoint`

Run the cloud release workflow after configuring these values. Credentials are
used only by provisioning and the identity server, never shipped in the app.
Bootstrap uses a temporary installation admin, verifies the deployment service
account, then removes that temporary user. Provisioner credentials stay in Secret
Manager and are masked in Actions; no real user/Health data is used for testing.

Delivery now builds both images, migrates/isolate database roles, brings up and
configures identity, then rolls out the application. A disposable synthetic user
exercises a real browser-protocol login, PKCE callback, profile/session ownership
and backchannel logout before the temporary user and its Robur data are deleted.
See [Keycloak container guidance](https://www.keycloak.org/server/containers) and
[temporary admin guidance](https://www.keycloak.org/server/bootstrap-admin-recovery).

### Graph-first overview

Web, iPhone and iPad lead with a single shared chart. Balanced, Training, Recovery
and Health presets select related signals; the metric library adds training type,
effort, session load and muscle groups alongside Health and score metrics.
Up to six lines keep the chart readable. The default relative scale maps each
metric's observed minimum/maximum in the visible period to 0/100; flat series
sit at 50. It compares patterns, not units or health quality. The date inspector
always shows original recorded values and missing observations stay absent.
Personal-baseline, recorded-unit, contribution and relationship modes remain in
chart settings. Reports and training details sit below the main chart.

## Local startup cache, import bounds and guidance (1.12)

The native app keeps a device-local, protected summary cache in its Caches
folder. It expires after seven days, excludes workout observations/splits and
cloud account records, and is limited to 20MB. Charts can show saved summaries
while a fresh Health read runs; a timestamp labels cached history. Account & sync
provides a clear-cache action. No new cloud sharing is enabled by caching.

Health sample reads use anchored batches of 1,000, one completion gate per page,
a 30-second timeout and cancellation checks. Imports exceeding 20,000 samples
fail with a visible message instead of allocating without a bound. Existing
history stays visible during refresh; a successful import replaces the cache.

Training guidance uses recorded minutes in the last seven days versus the
preceding 21 days (weekly average), with at least six prior sessions and a record
spanning 28 days. An increase above 25% prompts review; this is a product heuristic,
not a validated safety boundary. Three recorded Apple effort ratings of 7/10 or
higher prompt an easier-session option. Training mix prompts require three recent
sessions; unknown categories and missing ratings remain unknown. Guidance is
conditional on goals and recovery, never a diagnosis or injury prediction.
The approach follows [AIS guidance on monitoring individual load and response](https://www.ausport.gov.au/ais/position_statements/training-load-in-relation-to-loading-and-unloading-phases-of-training);
the numeric review prompts are Robur heuristics, not AIS prescriptions.

## Health startup recovery (1.12.1)

A successful simulator pipeline does not validate live Health permissions, query
failures or a particular device's Health dataset. The 1.12.1 regression tests
inject a failed summary read and an interrupted previous import. History runs
independently of summary success; optional summary categories fail independently.
Daily history is published before workout/effort processing. Startup no longer
reads a month's raw workout heart-rate observations; workout details remain
available on demand. One-shot startup queries have a 15-second deadline and
single-completion gate; paged history retains its per-page deadline.

The app records only a local import-in-progress marker and a static stage name.
An interrupted previous import prevents automatic retry until the user chooses
Retry Health loading, allowing cached charts and Account settings to open.
Account & sync offers a user-controlled diagnostic summary with version, OS and
stage names; no Health values, account identity or credentials are included.
This helps isolate real-device failures without treating fixture tests as proof
that a reported crash is fixed.

A device screenshot subsequently identified `Swift.CancellationError` in the
history error banner. History imports now run in a service-owned task rather
than inheriting a SwiftUI view task's cancellation. The serialized range queue
still coalesces changes to the latest selection. Regression tests cancel the
caller before and during an import and require the import to finish. Routine
cancellation is not presented as a Health permission/data failure.
