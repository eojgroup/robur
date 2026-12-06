# Robur architecture

Robur is a native Apple Health client with a private, optional account cloud and
an authenticated web dashboard. The active deployment is Cloud Run and Cloud SQL
in project `robur-505508`, London (`europe-west2`). The older GKE configuration in
`infra/gcp/terraform` and `infra/k8s` is retained for history and is not deployed.

## Experience and data flow

The native flow is **Today → Progress → Train → Account**. Today shows recovery,
fitness, measured cardio fitness, a training spectrum, reviewed muscle exposure
and general Health observations. Progress retains the combined timeline,
contribution charts, original values, correlations, reports and methodology.
Train combines the existing calendar and session workflow with direct session
drafts from a muscle diagram. Saving and calendar export remain explicit editor
actions. Account controls identity, devices, Health upload scope and deletion.

```text
Apple HealthKit on iPhone / iPad
  → paged, time-bounded import owned by HealthKitClient
  → protected local history cache (no raw sample arrays)
  → TrainingAnalysisWorker actor (shared historical scoring)
      → Today overview and Progress explorer
      → bounded device-only widget projection
  → optional, consented account upload
      → authenticated owner-scoped API
      → PostgreSQL records, plans and reviews
      → web overview / another signed-in Apple device
```

HealthKit remains the source of Apple observations. Account records supplement
missing fields on other devices; they are not written back into HealthKit or
re-uploaded as if newly measured on that device. Planned sessions and recorded
workouts are different records. Checking off a plan does not manufacture a
HealthKit workout. Muscle highlights come from saved review tags rather than
inferred muscle activation.

## Responsive import and caches

`HealthKitClient` owns each import independently of the SwiftUI task that starts
it. Changing a graph or leaving a screen cannot cancel the underlying import.
A serial request controller coalesces requests; daily summaries are published
before workout/effort processing finishes. Queries have page/sample bounds and
timeouts. Missing or failed optional categories do not block other data.
Workout heart-rate details and splits are loaded on demand instead of importing
all raw samples on startup. An interrupted-import recovery state allows an
explicit retry while preserving existing data.

`HealthHistoryCache` stores bounded daily summaries, workouts without raw heart
samples or splits, a reference baseline on the device; fitness readings are reconstructed from these summaries.
The file uses complete-until-first-authentication data protection and is excluded
from backup. It restores before a network or Health refresh, is freshness/range
aware and rejects oversized, future-dated or malformed caches. Cached
values stay visible during refresh. Local health-summary changes have a separate
revision from a lightweight current-day refresh, so automatic uploads do not
miss a completed history import.

An owner-keyed, protected account-summary cache makes previously synced data
available on a subsequent launch. It is cleared on account disconnection,
revocation and deletion. Cloud cache status is shown until the next successful
sync. User data never crosses account cache keys.

`TrainingAnalysisWorker` serializes scoring away from the main actor and reuses
matching summary and analytics snapshots briefly. Today builds a bounded
projection on a separate actor. Graphs render bounded series; missing data stays
missing instead of becoming zero or an invented trend.

## Widgets

Recovery, fitness trajectory, general Health signals and muscle exposure have
widget views. The iOS app writes a maximum 64 KiB summary to a dedicated shared
keychain access group. It contains dated aggregates, bounded trend points and
muscle counts, without raw Health observations, workout notes or account
credentials. The item uses `AfterFirstUnlockThisDeviceOnly`, with keychain
synchronization disabled. Existing credential groups remain first in each
app's entitlement list so adding the overview group does not move credentials.
See [Apple's keychain sharing model](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps).

Widgets use the app's actual scores and methodology when that projection is
available, show freshness and request a future timeline refresh. A limited,
bounded local HealthKit fallback supports a widget before the app has produced
its projection. Watch widgets use the Watch's available Health data; the iOS
keychain projection is not transported to the Watch. Widget refresh timing is
controlled by WidgetKit, not a promise of continuous background processing.

## Interpretation and Health scope

Recovery and fitness are transparent Robur wellness indices, versioned in
`RecoveryInsights`, not clinical or injury-risk scores. Coverage, baseline days
and score components remain inspectable. VO₂ max is a dated Health observation;
strength or sport minutes are not converted into measured aerobic fitness.
Training labels can contextualize complementary activities, but cannot measure
coordination, muscle strength or biological muscle recovery.

Readers cover workouts and effort, sleep, steps, exercise and stand time,
active energy, resting heart rate, HRV (SDNN), cardio fitness, respiratory rate,
oxygen saturation and body measurements. Availability depends on hardware,
recorded observations and the user's chosen permissions. This is not a claim to
read every HealthKit type, medical record, ECG or clinical category. Additional
categories need explicit permission, unit/aggregation semantics and UI context.

## Optional cross-device cloud

Health upload defaults to off. Signing in syncs account plans and reviews;
it does not automatically authorize Health export. Users separately select
Health sync, detailed samples and workout reviews. Automatic Health upload is
restricted to the recent 90-day summary window and strips raw samples/reviews.
Manual full-history or detailed export follows the chosen scope. Upload batches
are validated server-side and scoped to the authenticated owner. Deletion and
consent endpoints remain part of account management.

Apple Health data is used for the user's own health and fitness features, not
advertising or data brokerage. Robur does not store Health data through iCloud.
Cloud SQL retains seven daily backups; deleted records can remain in those
backups until expiry, and operators must reapply deletion requests after a
restore before opening the service. See [cloud deployment and retention](cloud-health-deployment.md)
and [Apple's Health privacy requirements](https://developer.apple.com/app-store/review/guidelines/#health-and-health-research).

## Live services and identity

| Service | Current deployment |
| --- | --- |
| Web and Node API | `robur-health`, Cloud Run, minimum 0 / maximum 1 instance |
| Managed accounts | Dedicated `robur-identity` Keycloak service, separate Robur realm |
| PostgreSQL | `robur-health-sql`, PostgreSQL 17, `db-f1-micro`, fixed 10 GB SSD |
| Application database | `robur`, restricted runtime database login |
| Identity database | `robur_identity`, isolated database and login on the same instance |
| Secrets and deployment | Secret Manager; GitHub OIDC; separate runtime and migration identities |

The application is at https://robur-health-ydne76eqcq-nw.a.run.app.
The identity issuer is
https://robur-identity-112122569407.europe-west2.run.app/realms/robur.
Keycloak provides registration, password, MFA and session/account controls.
Legacy native Google and Apple sign-in paths remain supported; the Keycloak
Google/Apple brokers and email delivery require separately configured provider
and SMTP secrets. An implementation is not evidence those external credentials
have been supplied.

Cloud SQL is the always-on cost. Both application and identity compute can
scale to zero, with cold-start latency. This is a single-zone beta with bounded
instance count and storage, not a high-availability deployment. Budget alerts
are not spending caps. This redesign adds no cloud service or larger instance.

## Delivery and verification

`apple-build.yml` compiles iPhone/iPad, Watch and widget targets, runs native
regression tests and captures light/dark phone/tablet previews. Trusted main
pushes archive and distribute to TestFlight after those checks pass.
`cloud-run-deploy.yml` validates web/API code, builds the immutable application
image, migrates the database, configures identity and deploys the cloud service.
Apple diagnostics is a separate manual workflow. Legacy GKE/Terraform deployment
gates remain disabled.

Changes are collected into one reviewed main push to avoid duplicate Apple
archives and cloud builds. A successful simulator/build pipeline verifies the
release artifacts; a physical-device Health import still needs real-device
confirmation when no crash report is available.
