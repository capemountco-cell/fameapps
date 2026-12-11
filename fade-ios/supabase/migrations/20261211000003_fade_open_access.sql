-- Internal MVP: FADE runs without sign-in. Any client holding the project's
-- public anon key may read and write the fade_ tables (shared shop data).
-- Only fade_ tables are affected; nothing else in the project changes.
-- To restore per-user privacy later, drop the *_open policies and the anon grant.

alter table public.fade_clients        alter column owner_id drop not null;
alter table public.fade_sessions       alter column owner_id drop not null;
alter table public.fade_session_events alter column owner_id drop not null;
alter table public.fade_feedback       alter column owner_id drop not null;

create policy fade_clients_open on public.fade_clients for all to anon, authenticated
  using (true) with check (true);
create policy fade_sessions_open on public.fade_sessions for all to anon, authenticated
  using (true) with check (true);
create policy fade_session_events_open on public.fade_session_events for all to anon, authenticated
  using (true) with check (exists (select 1 from public.fade_sessions s where s.id = session_id));
create policy fade_feedback_open on public.fade_feedback for all to anon, authenticated
  using (true) with check (exists (select 1 from public.fade_sessions s where s.id = session_id));

grant select, insert, update, delete on
  public.fade_clients, public.fade_sessions,
  public.fade_session_events, public.fade_feedback to anon;
