-- Beginner mode: likeness photos -> personalised Seedance step videos.
-- Photos and videos are private; only the fade-video edge function (service
-- role) reads or writes them. Nothing here is readable with the anon key.

create table if not exists public.fade_video_jobs (
  id uuid primary key default gen_random_uuid(),
  kit_id uuid not null,                 -- one kit per person (the app's client id)
  style_id text not null,
  step_id text not null,
  prediction_id text,
  model text not null,
  status text not null default 'starting'
    check (status in ('starting','processing','succeeded','failed','canceled')),
  video_path text,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists fade_video_jobs_kit_idx on public.fade_video_jobs(kit_id, style_id, created_at desc);
alter table public.fade_video_jobs enable row level security;
-- No policies: anon/authenticated cannot read or write; the function uses the service role.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('fade-likeness', 'fade-likeness', false, 6291456, array['image/jpeg'])
on conflict (id) do nothing;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('fade-videos', 'fade-videos', false, 104857600, array['video/mp4'])
on conflict (id) do nothing;
