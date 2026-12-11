-- Extra per-session counters and the client's hair type at the time of the cut.
alter table public.fade_sessions
  add column if not exists hair_type text,
  add column if not exists speed_alert_count int not null default 0,
  add column if not exists ear_alert_count int not null default 0,
  add column if not exists issue_count int not null default 0;
