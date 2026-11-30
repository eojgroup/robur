create table if not exists account_event (
  owner_id text not null references health_account(owner_id) on delete cascade,
  event_kind text not null check(event_kind in ('plan','review')),
  event_id text not null,
  edited_at timestamptz not null,
  deleted boolean not null default false,
  payload jsonb not null,
  primary key(owner_id,event_kind,event_id)
);
