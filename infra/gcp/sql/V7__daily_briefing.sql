create table account_briefing (
  owner_id text primary key references health_account(owner_id) on delete cascade,
  email text,
  verified boolean not null default false,
  enabled boolean not null default false
);
create table briefing_delivery (
  owner_id text references health_account(owner_id) on delete cascade,
  local_day date not null,
  status text not null check(status in ('claimed','sent','failed')),
  attempted_at timestamptz not null default now(),
  primary key(owner_id,local_day)
);
create table briefing_unsubscribe (
  token_hash text primary key,
  owner_id text not null references health_account(owner_id) on delete cascade
);
