alter table account_identity drop constraint if exists account_identity_provider_check;
alter table account_identity add constraint account_identity_provider_check check(provider in ('apple','oidc'));
alter table health_sync_device add column if not exists oidc_session_id text;
create index if not exists health_device_oidc_session_idx on health_sync_device(oidc_session_id);
create table if not exists auth_flow (
  id_hash text primary key,
  payload jsonb not null,
  expires_at timestamptz not null
);
create table if not exists account_profile (
  owner_id text primary key references health_account(owner_id) on delete cascade,
  display_name text not null default '',
  time_zone text not null default 'UTC'
);
