create table if not exists account_identity (
  provider text not null check(provider = 'apple'),
  subject text not null,
  owner_id text not null references health_account(owner_id) on delete cascade,
  primary key(provider,subject)
);
create table if not exists auth_challenge (
  nonce_hash text primary key,
  expires_at timestamptz not null
);
