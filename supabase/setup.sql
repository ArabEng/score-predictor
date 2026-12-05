-- Score Predictor League — database setup for Supabase.
-- Run this once in Supabase: SQL Editor > New query > paste > Run.
-- Then run seed.sql the same way to load the fixtures.
--
-- Change 'Alaaddin' below to the exact name you will sign up with.
-- The first person to join with that name becomes the league organiser (admin).

create extension if not exists pgcrypto with schema extensions;

-- ---------- tables ----------
create table if not exists public.matches (
  id          text primary key,
  comp        text not null check (comp in ('PL','LL','UCL')),
  home        text not null,
  away        text not null,
  ko          timestamptz not null,           -- kick-off; picks lock at this moment
  tbc         boolean not null default false, -- true while the kick-off time is provisional
  pd          date,                           -- provisional match date while tbc
  rd          text,                           -- round label, e.g. 'MD 17'
  home_score  smallint,
  away_score  smallint
);

create table if not exists public.players (
  id           uuid primary key default gen_random_uuid(),
  name         text not null,
  pin_hash     text not null,
  token        uuid not null default gen_random_uuid(),
  is_admin     boolean not null default false,
  failed       int not null default 0,
  locked_until timestamptz,
  created_at   timestamptz not null default now()
);
create unique index if not exists players_name_ci on public.players (lower(name));
create unique index if not exists players_token on public.players (token);

create table if not exists public.picks (
  player_id uuid not null references public.players(id) on delete cascade,
  match_id  text not null references public.matches(id) on delete cascade,
  h         smallint not null check (h between 0 and 30),
  a         smallint not null check (a between 0 and 30),
  saved_at  timestamptz not null default now(),
  primary key (player_id, match_id)
);

create table if not exists public.app_config (
  id         int primary key default 1 check (id = 1),
  admin_name text not null
);
insert into public.app_config (admin_name) values ('Alaaddin')
  on conflict (id) do update set admin_name = excluded.admin_name;

-- ---------- access: the browser may only read fixtures directly ----------
alter table public.matches    enable row level security;
alter table public.players    enable row level security;
alter table public.picks      enable row level security;
alter table public.app_config enable row level security;

drop policy if exists matches_read on public.matches;
create policy matches_read on public.matches for select to anon, authenticated using (true);

revoke all on public.matches, public.players, public.picks, public.app_config from anon, authenticated;
grant select on public.matches to anon, authenticated;

-- ---------- functions (everything else goes through these) ----------

-- Join the league with a new name + 4-digit PIN.
create or replace function public.register(p_name text, p_pin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare v_name text := btrim(coalesce(p_name,'')); v_admin boolean; v_tok uuid;
begin
  if length(v_name) < 1 or length(v_name) > 24 then return json_build_object('error','bad_name'); end if;
  if coalesce(p_pin,'') !~ '^[0-9]{4}$' then return json_build_object('error','bad_pin'); end if;
  if exists (select 1 from players where lower(name) = lower(v_name)) then return json_build_object('error','name_taken'); end if;
  select lower(admin_name) = lower(v_name) and not exists (select 1 from players where is_admin)
    into v_admin from app_config where id = 1;
  insert into players (name, pin_hash, is_admin)
    values (v_name, crypt(p_pin, gen_salt('bf')), coalesce(v_admin, false))
    returning token into v_tok;
  return json_build_object('token', v_tok);
end $$;

-- Sign in on another phone. 5 wrong PINs locks the name for 15 minutes.
create or replace function public.login(p_name text, p_pin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare r players;
begin
  select * into r from players where lower(name) = lower(btrim(coalesce(p_name,'')));
  if not found then return json_build_object('error','bad_login'); end if;
  if r.locked_until is not null and r.locked_until > now() then return json_build_object('error','locked'); end if;
  if r.pin_hash = crypt(coalesce(p_pin,''), r.pin_hash) then
    update players set failed = 0, locked_until = null where id = r.id;
    return json_build_object('token', r.token);
  end if;
  update players
     set failed = case when failed + 1 >= 5 then 0 else failed + 1 end,
         locked_until = case when failed + 1 >= 5 then now() + interval '15 minutes' else null end
   where id = r.id;
  return json_build_object('error','bad_login');
end $$;

create or replace function public.me(p_token uuid)
returns json language sql stable security definer set search_path = public as $$
  select coalesce((select json_build_object('id', id, 'name', name, 'is_admin', is_admin)
                     from players where token = p_token), json_build_object('error','auth'));
$$;

-- Save or change a pick. Refused once the match has kicked off (server time).
create or replace function public.save_pick(p_token uuid, p_match text, p_h int, p_a int)
returns json language plpgsql security definer set search_path = public as $$
declare v_player uuid; m matches;
begin
  select id into v_player from players where token = p_token;
  if v_player is null then return json_build_object('error','auth'); end if;
  select * into m from matches where id = p_match;
  if not found then return json_build_object('error','no_match'); end if;
  if now() >= m.ko then return json_build_object('error','locked'); end if;
  if p_h is null or p_a is null or p_h < 0 or p_a < 0 or p_h > 30 or p_a > 30 then
    return json_build_object('error','bad_score');
  end if;
  insert into picks (player_id, match_id, h, a, saved_at) values (v_player, p_match, p_h, p_a, now())
  on conflict (player_id, match_id) do update set h = excluded.h, a = excluded.a, saved_at = now();
  return json_build_object('ok', true);
end $$;

-- Your own picks, including ones not locked yet.
create or replace function public.my_picks(p_token uuid)
returns table (match_id text, h smallint, a smallint)
language sql stable security definer set search_path = public as $$
  select pk.match_id, pk.h, pk.a from picks pk join players p on p.id = pk.player_id where p.token = p_token;
$$;

-- Everyone's names and every pick on matches that have kicked off.
create or replace function public.board()
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'players', (select coalesce(json_agg(json_build_object('id', id, 'name', name) order by created_at), '[]'::json) from players),
    'picks',   (select coalesce(json_agg(json_build_object('p', pk.player_id, 'm', pk.match_id, 'h', pk.h, 'a', pk.a)), '[]'::json)
                  from picks pk join matches m on m.id = pk.match_id where m.ko <= now()),
    'now',     now()
  );
$$;

-- ---------- organiser-only functions ----------
create or replace function public._is_admin(p_token uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin from players where token = p_token), false);
$$;

create or replace function public.admin_set_result(p_token uuid, p_match text, p_hs int, p_as int)
returns json language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_token) then return json_build_object('error','not_admin'); end if;
  if (p_hs is null) <> (p_as is null) or p_hs < 0 or p_as < 0 then return json_build_object('error','bad_score'); end if;
  update matches set home_score = p_hs, away_score = p_as where id = p_match;
  if not found then return json_build_object('error','no_match'); end if;
  return json_build_object('ok', true);
end $$;

create or replace function public.admin_add_match(p_token uuid, p_comp text, p_home text, p_away text, p_ko timestamptz, p_rd text default null)
returns json language plpgsql security definer set search_path = public as $$
declare v_id text := 'x-' || replace(gen_random_uuid()::text, '-', '');
begin
  if not _is_admin(p_token) then return json_build_object('error','not_admin'); end if;
  if p_comp not in ('PL','LL','UCL') or btrim(coalesce(p_home,'')) = '' or btrim(coalesce(p_away,'')) = '' or p_ko is null then
    return json_build_object('error','bad_match');
  end if;
  insert into matches (id, comp, home, away, ko, rd) values (v_id, p_comp, btrim(p_home), btrim(p_away), p_ko, p_rd);
  return json_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.admin_set_kickoff(p_token uuid, p_match text, p_ko timestamptz, p_tbc boolean default false)
returns json language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_token) then return json_build_object('error','not_admin'); end if;
  update matches set ko = p_ko, tbc = coalesce(p_tbc, false), pd = case when coalesce(p_tbc,false) then pd else null end
   where id = p_match;
  if not found then return json_build_object('error','no_match'); end if;
  return json_build_object('ok', true);
end $$;

create or replace function public.admin_delete_match(p_token uuid, p_match text)
returns json language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_token) then return json_build_object('error','not_admin'); end if;
  delete from matches where id = p_match;
  return json_build_object('ok', true);
end $$;

-- Reset a friend's forgotten PIN (also signs them out of their other phones).
create or replace function public.admin_reset_pin(p_token uuid, p_name text, p_pin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  if not _is_admin(p_token) then return json_build_object('error','not_admin'); end if;
  if coalesce(p_pin,'') !~ '^[0-9]{4}$' then return json_build_object('error','bad_pin'); end if;
  update players set pin_hash = crypt(p_pin, gen_salt('bf')), token = gen_random_uuid(), failed = 0, locked_until = null
   where lower(name) = lower(btrim(coalesce(p_name,'')));
  if not found then return json_build_object('error','no_player'); end if;
  return json_build_object('ok', true);
end $$;

-- Remove a player and their picks.
create or replace function public.admin_remove_player(p_token uuid, p_name text)
returns json language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_token) then return json_build_object('error','not_admin'); end if;
  delete from players where lower(name) = lower(btrim(coalesce(p_name,''))) and not is_admin;
  if not found then return json_build_object('error','no_player'); end if;
  return json_build_object('ok', true);
end $$;

-- Only these functions can be called from the browser.
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function
  public.register(text,text), public.login(text,text), public.me(uuid),
  public.save_pick(uuid,text,int,int), public.my_picks(uuid), public.board(),
  public.admin_set_result(uuid,text,int,int), public.admin_add_match(uuid,text,text,text,timestamptz,text),
  public.admin_set_kickoff(uuid,text,timestamptz,boolean), public.admin_delete_match(uuid,text),
  public.admin_reset_pin(uuid,text,text), public.admin_remove_player(uuid,text)
to anon, authenticated;
