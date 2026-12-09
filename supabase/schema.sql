-- ARTRIKO gallery database (already applied to the Supabase project "ArtRikoGallery").
-- Kept here for reference and for setting up a fresh project. Contains no secrets.
-- After running it: insert your admin email into public.admins, and a random
-- value into public.private_config (key 'visit_secret') matching VISIT_SECRET in Vercel.

create table public.admins (email text primary key);
alter table public.admins enable row level security;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins a where lower(a.email) = lower(coalesce(auth.jwt() ->> 'email','')));
$$;

create table public.works (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  height_cm numeric,
  materials text,
  status text not null default 'show' check (status in ('sale','show')),
  summary text,
  character text,
  category text,
  scale text,
  tech text,
  media jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.works enable row level security;
create policy "works are public" on public.works for select to anon, authenticated using (true);
create policy "admins insert works" on public.works for insert to authenticated with check ((select public.is_admin()));
create policy "admins update works" on public.works for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy "admins delete works" on public.works for delete to authenticated using ((select public.is_admin()));
create index works_created_at_idx on public.works (created_at desc);

create table public.settings (key text primary key, value jsonb, updated_at timestamptz not null default now());
alter table public.settings enable row level security;
create policy "public settings readable" on public.settings for select to anon, authenticated using (key in ('texts','room') or (select public.is_admin()));
create policy "admins insert settings" on public.settings for insert to authenticated with check ((select public.is_admin()));
create policy "admins update settings" on public.settings for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy "admins delete settings" on public.settings for delete to authenticated using ((select public.is_admin()));

create table public.visits (id bigint generated always as identity primary key, ip_hash text not null, created_at timestamptz not null default now());
alter table public.visits enable row level security;
create index visits_ip_time_idx on public.visits (ip_hash, created_at desc);

create table public.private_config (key text primary key, value text not null);
alter table public.private_config enable row level security;

create or replace function public.record_visit(p_secret text, p_ip_hash text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare ok boolean;
begin
  select exists(select 1 from public.private_config c where c.key = 'visit_secret' and c.value = p_secret) into ok;
  if not ok or p_ip_hash is null or length(p_ip_hash) < 16 then return false; end if;
  if exists (select 1 from public.visits v where v.ip_hash = p_ip_hash and v.created_at > now() - interval '10 minutes') then return false; end if;
  insert into public.visits (ip_hash) values (p_ip_hash);
  return true;
end $$;

create or replace function public.visit_stats() returns json
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then return null; end if;
  return json_build_object(
    'total', (select count(*) from public.visits),
    'today', (select count(*) from public.visits where created_at >= date_trunc('day', now() at time zone 'Asia/Jerusalem') at time zone 'Asia/Jerusalem'),
    'week',  (select count(*) from public.visits where created_at >= now() - interval '7 days'));
end $$;
revoke execute on function public.visit_stats() from anon, public;

insert into storage.buckets (id, name, public, file_size_limit) values ('gallery', 'gallery', true, 104857600) on conflict (id) do nothing;
create policy "admins upload gallery files" on storage.objects for insert to authenticated with check (bucket_id = 'gallery' and (select public.is_admin()));
create policy "admins update gallery files" on storage.objects for update to authenticated using (bucket_id = 'gallery' and (select public.is_admin()));
create policy "admins delete gallery files" on storage.objects for delete to authenticated using (bucket_id = 'gallery' and (select public.is_admin()));

-- How a piece is shown in the size illustration: standing on the floor or hanging on the wall
alter table public.works add column if not exists mount text not null default 'stand' check (mount in ('stand','wall'));

-- Click counting per area (collector's guide, workshop request, "I want this", opening a piece, social links).
-- Same visitor + same area is counted once per 10 minutes. Recorded through /api/visit with {kind}.
create table if not exists public.events (id bigint generated always as identity primary key, kind text not null, ip_hash text not null, created_at timestamptz not null default now());
alter table public.events enable row level security;
create index if not exists events_ip_kind_time_idx on public.events (ip_hash, kind, created_at desc);
create index if not exists events_kind_time_idx on public.events (kind, created_at desc);
create or replace function public.record_event(p_secret text, p_ip_hash text, p_kind text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare ok boolean;
begin
  select exists(select 1 from public.private_config c where c.key = 'visit_secret' and c.value = p_secret) into ok;
  if not ok or p_ip_hash is null or length(p_ip_hash) < 16 then return false; end if;
  if p_kind is null or p_kind not in ('guide','learn','want','work','ig','tt','wa') then return false; end if;
  if exists (select 1 from public.events e where e.ip_hash = p_ip_hash and e.kind = p_kind and e.created_at > now() - interval '10 minutes') then return false; end if;
  insert into public.events (kind, ip_hash) values (p_kind, p_ip_hash);
  return true;
end $$;
create or replace function public.event_stats() returns json
language plpgsql stable security definer set search_path = '' as $$
declare d0 timestamptz := date_trunc('day', now() at time zone 'Asia/Jerusalem') at time zone 'Asia/Jerusalem';
begin
  if not public.is_admin() then return null; end if;
  return coalesce((select json_object_agg(kind, json_build_object('today', t, 'week', w, 'total', a)) from (
    select kind, count(*) filter (where created_at >= d0) t, count(*) filter (where created_at >= now() - interval '7 days') w, count(*) a
    from public.events group by kind) s), '{}'::json);
end $$;
revoke execute on function public.event_stats() from anon, public;

-- 2026-10-04: anonymous device id (random, stored only as a salted hash) for unique visitors,
-- plus visit_analytics(p_days) for the admin charts. Applied as migration "visitor_ids_and_analytics":
-- visits/events get a visitor_hash column; record_visit(p_secret, p_ip_hash, p_visitor_hash) and
-- record_event(p_secret, p_ip_hash, p_kind, p_visitor_hash) dedupe per visitor (or IP when no id);
-- visit_analytics returns uniques (today/week/month/total), days, months, hours and weekdays in Israel time.

-- 2026-10-05: works.sort_order (double precision, null = not placed yet, shown first). Migration "works_sort_order".
-- 2026-10-04: migration "gifts_and_reviews": works.section ('collect'|'gift'); reviews table (pending until the
-- admin approves; public reads approved only); review_ips (salted IP hash, private, 3 reviews/day limit);
-- submit_review(...) security-definer RPC called by /api/review; storage bucket "reviews" (public, images up to 4MB,
-- anyone may add under u/, only admins may delete).

-- migration: works_process_photos
-- Optional "behind the scenes" photos per work: [{url, cap}] (small JPEGs, shown in a uniform black frame).
alter table public.works add column if not exists process jsonb not null default '[]'::jsonb;

-- migration: work_likes
-- Likes per work, one per device (salted hash of a random browser id). Changed only through toggle_like
-- (called by /api/like with the server secret). like_counts() shows public counts only from 5 likes;
-- the admin sees every count.
--   table public.work_likes (work_id, visitor_hash, ip_hash, active, created_at), RLS on, no policies
--   function public.toggle_like(p_secret, p_work, p_visitor_hash, p_ip_hash, p_like) returns integer
--   function public.like_counts() returns table(work_id, likes)

-- ============ Data API grants (Supabase change, 30 Oct 2026) ============
-- New tables in "public" no longer get Data API access automatically. Existing tables keep theirs.
-- If this schema is ever rebuilt (new project, branch, db reset), run these grants too.
-- Row Level Security still decides what each role may actually see or change.
-- The browser reads and writes only these three tables directly; everything else goes through
-- security-definer functions (record_event, toggle_like, like_counts ...), which need no table grants.
grant select on public.works, public.settings, public.reviews to anon;
grant select, insert, update, delete on public.works, public.settings, public.reviews to authenticated;
grant insert on public.reviews to anon;
grant select, insert, update, delete on all tables in schema public to service_role;
-- When adding a NEW table later: add its grants in the same migration that creates it.

-- ============ "Snatched this week" ============
-- works.sold_at is stamped by a trigger when status changes from 'sale' to anything else,
-- and cleared when it goes back to 'sale'. The site shows "נחטף השבוע!" for 7 days after it.
--   column public.works.sold_at timestamptz
--   function public.works_track_sold() + trigger works_track_sold (before insert or update)

-- ============ Tips page: equipment recommendations from visitors ============
-- migration "tip_recs_community" (2026-12-09): table public.tip_recs (name, product, body, link, photo, status
-- pending|approved|hidden), private table tip_rec_ips (salted IP hash, 3 per day), RLS: the public reads approved
-- only, admins update/delete. Visitors insert only through submit_tip_rec(...), called by /api/rec with the server
-- secret. Photos go to the "reviews" bucket under u/. Approval happens in the admin panel (Reviews tab).
