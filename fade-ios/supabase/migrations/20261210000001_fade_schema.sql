-- FADE: live haircut coach. Tables are prefixed fade_ because this Supabase
-- project is shared with other apps. No video or images are ever stored:
-- only session metadata, coverage numbers, cue events and ratings.

create table if not exists public.fade_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text,
  created_at timestamptz not null default now()
);
comment on table public.fade_profiles is 'fade: one row per FADE iOS user (the person cutting). Owner-only RLS.';

create table if not exists public.fade_clients (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 120),
  hair_type text not null default 'straight',
  notes text not null default '' check (char_length(notes) <= 4000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table public.fade_clients is 'fade: people getting a haircut, created by the cutter. Owner-only RLS.';
create index if not exists fade_clients_owner_idx on public.fade_clients(owner_id);

create table if not exists public.fade_sessions (
  id uuid primary key,                       -- generated on device so sessions can be logged offline
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  client_id uuid references public.fade_clients(id) on delete set null,
  client_name text,
  template_id text not null,
  template_version int not null default 1,
  started_at timestamptz not null,
  ended_at timestamptz,
  status text not null default 'in_progress' check (status in ('in_progress','completed','abandoned')),
  step_durations jsonb not null default '[]'::jsonb,   -- [{step_id, zone, seconds}]
  coverage jsonb not null default '{}'::jsonb,         -- {zone: {fraction, state}}
  cue_count int not null default 0,
  motion_alert_count int not null default 0,
  tracking_mode text,                                  -- arkit | vision
  device_model text,
  app_version text,
  created_at timestamptz not null default now()
);
comment on table public.fade_sessions is 'fade: one haircut session (template, timings, per-zone coverage). No video stored. Owner-only RLS.';
create index if not exists fade_sessions_owner_idx on public.fade_sessions(owner_id, started_at desc);

create table if not exists public.fade_session_events (
  id uuid primary key,
  session_id uuid not null references public.fade_sessions(id) on delete cascade,
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  at timestamptz not null,
  t_ms int not null,                                   -- ms since session start
  kind text not null,                                  -- cue | step | motion_alert | speed_alert | pause | resume | issue | coach
  name text not null,
  step_index int,
  zone text,
  payload jsonb not null default '{}'::jsonb
);
comment on table public.fade_session_events is 'fade: timeline events inside a session (cues fired, step changes, motion alerts). Owner-only RLS.';
create index if not exists fade_session_events_session_idx on public.fade_session_events(session_id, t_ms);

create table if not exists public.fade_feedback (
  session_id uuid primary key references public.fade_sessions(id) on delete cascade,
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  cutter_rating smallint check (cutter_rating between 1 and 5),
  client_rating smallint check (client_rating between 1 and 5),
  notes text not null default '' check (char_length(notes) <= 8000),
  created_at timestamptz not null default now()
);
comment on table public.fade_feedback is 'fade: post-cut ratings from cutter and client plus notes. Owner-only RLS.';

alter table public.fade_profiles enable row level security;
alter table public.fade_clients enable row level security;
alter table public.fade_sessions enable row level security;
alter table public.fade_session_events enable row level security;
alter table public.fade_feedback enable row level security;

create policy fade_profiles_own on public.fade_profiles for all to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));
create policy fade_clients_own on public.fade_clients for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy fade_sessions_own on public.fade_sessions for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy fade_session_events_own on public.fade_session_events for all to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid())
    and exists (select 1 from public.fade_sessions s where s.id = session_id and s.owner_id = (select auth.uid())));
create policy fade_feedback_own on public.fade_feedback for all to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid())
    and exists (select 1 from public.fade_sessions s where s.id = session_id and s.owner_id = (select auth.uid())));

grant select, insert, update, delete on
  public.fade_profiles, public.fade_clients, public.fade_sessions,
  public.fade_session_events, public.fade_feedback to authenticated;

-- Cue audio (ElevenLabs TTS). Public read: it is only generic coaching phrases.
-- Written only by the fade-cues edge function with the service role.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('fade-cues', 'fade-cues', true, 2097152, array['audio/mpeg'])
on conflict (id) do nothing;
