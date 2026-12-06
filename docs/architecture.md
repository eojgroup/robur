# Robur architecture

Robur is a native Apple Health client with a private, optional account cloud and
an authenticated web dashboard. The active deployment is Cloud Run and Cloud SQL
in project `robur-505508`, London (`europe-west2`). The older GKE configuration in
`infra/gcp/terraform` and `infra/k8s` is retained for history and is not deployed.

## Experience and data flow

The native flow is **Analyze → Train → Account**. Analyze is a bounded technical
analysis workspace: a shared chart stays visible above or beside an inspector.
Metric tags show original values, a crosshair selects a day, and Signals,
Muscles, Sessions and Map switch the secondary panel. Variations compare a
metric with its own preceding 30-day observed baseline; seven prior observations
are required. Detailed reports and contribution/correlation tools remain
available from the chart toolbar. Train preserves the existing calendar and
session editor; the muscle inspector can draft a session directly. Account
controls identity, devices, upload scope and deletion.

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
HealthKit workout. Muscle heat intensity ranks associated session minutes from saved review tags.
A multi-tag session contributes its full duration to each tagged region; those
values do not add up to exclusive activation time. Unknown tags remain unknown.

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

One interactive analytics widget exposes recovery, fitness, activity and muscle
filters, period controls and an open-app action. Large layouts support metric
toggles. These are modes of one widget rather than five separate registrations.
AppIntent actions change bounded, device-only preferences; they do not launch
Health imports, change consent or upload records. Interactive Watch widgets
require watchOS 11; watchOS 10 opens the app for filter controls.

The app writes a maximum 64 KiB summary to a dedicated shared keychain access
group. It contains dated aggregates, bounded trend points and muscle counts and
associated session minutes, without raw Health observations, workout notes or
account credentials. The item uses `AfterFirstUnlockThisDeviceOnly`, with
keychain synchronization disabled. Existing credential groups remain first in
each app's entitlement list. See [Apple's keychain sharing model](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps).

The iOS app and its widget share an iOS projection. The Watch app and Watch widget
share a separate, physically Watch-local projection and filter preferences. They
do not transport the iOS keychain item or connect to the account database. The
Watch presents a compact chart, filter tags and muscle heatmap, while preserving
workout recording and review controls. Limited, bounded local HealthKit fallback
queries support a widget before its app produces a projection. Freshness remains
visible; WidgetKit controls background refresh timing.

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

## Location and workout routes

The Map inspector and workout detail screen can request an existing workout's
route from HealthKit. Authorization and route queries happen only after the
explicit map action. Route points are validated, bounded and downsampled for
MapKit display, with query timeouts and a small in-memory cache. They are never
added to summary caches, widget projections or account exports. This feature
uses Apple Maps for map tiles, does not start background location tracking and
does not record a new route. A missing route cannot be distinguished from denied
read access. See [Apple's route reader](https://developer.apple.com/documentation/healthkit/reading-route-data).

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
