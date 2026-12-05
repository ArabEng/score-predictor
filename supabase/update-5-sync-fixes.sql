-- Update 5: auto-sync fixes found on the first live run.
--  * League games (Premier League, LaLiga) now link by home + away team alone. Each pairing
--    happens once a season, so a game moved weeks earlier or later still links up.
--  * League games missing from our list (postponed games from earlier rounds) are added
--    when they're still to be played.
--  * Games played before our fixture list starts are ignored instead of counted as unmatched.
--  * If a game kicks off earlier than our list said, it locks at the real kick-off and any
--    pick saved after the real kick-off is removed.
--  * New team spelling: PAE AEK.
-- Run once in Supabase: SQL Editor > New query > paste > Run. Safe to run again.

insert into public.team_alias (alias, team) values ('pae aek','AEK Athens')
on conflict (alias) do update set team = excluded.team;

create or replace function public.sync_apply(j jsonb, p_fdcomp text)
returns json language plpgsql security definer set search_path = public as $$
declare
  x jsonb; v_comp text := case p_fdcomp when 'PL' then 'PL' when 'PD' then 'LL' else 'UCL' end;
  v_league boolean := p_fdcomp in ('PL','PD');
  v_fd bigint; v_utc timestamptz; v_status text; v_stage text; v_md int;
  hn text; hs text; an text; ash text; mid text; m matches;
  sc jsonb; g_h int; g_a int; v_rd text; v_leg int; v_first timestamptz;
  n_res int := 0; n_ko int := 0; n_add int := 0; n_un int := 0;
begin
  select min(ko) into v_first from matches where comp = v_comp and id not like '%-fd-%';
  for x in select * from jsonb_array_elements(coalesce(j->'matches','[]'::jsonb)) loop
    v_fd := (x->>'id')::bigint; v_utc := (x->>'utcDate')::timestamptz;
    v_status := x->>'status'; v_stage := coalesce(x->>'stage',''); v_md := nullif(x->>'matchday','')::int;
    hn := x->'homeTeam'->>'name'; hs := x->'homeTeam'->>'shortName';
    an := x->'awayTeam'->>'name'; ash := x->'awayTeam'->>'shortName';
    if hn is null or an is null then continue; end if;          -- teams not known yet

    mid := (select id from matches where fd_id = v_fd);
    if mid is null then
      select id into mid from matches mm
       where mm.comp = v_comp and mm.fd_id is null
         and _team_is(mm.home, hn, hs) and _team_is(mm.away, an, ash)
         and (v_league or abs(extract(epoch from (case when mm.tbc and mm.pd is not null then ((mm.pd + time '12:00') at time zone 'UTC') else mm.ko end) - v_utc)) < 5*86400)
       order by abs(extract(epoch from (mm.ko - v_utc))) limit 1;
      if mid is not null then update matches set fd_id = v_fd where id = mid; end if;
    end if;

    -- league game missing from our list (e.g. postponed from an earlier round): add it if still to be played
    if mid is null and v_league and v_utc > now() and v_status in ('TIMED','SCHEDULED') then
      mid := lower(v_comp) || '-fd-' || v_fd;
      insert into matches (id, comp, home, away, ko, tbc, pd, rd, fd_id)
      values (mid, v_comp, _team_name(hn, hs), _team_name(an, ash), v_utc, v_status <> 'TIMED',
              case when v_status <> 'TIMED' then (v_utc at time zone 'UTC')::date end,
              case when v_md is not null then 'MD ' || v_md end, v_fd)
      on conflict (id) do nothing;
      n_add := n_add + 1;
    end if;

    -- new Champions League knockout tie
    if mid is null and v_comp = 'UCL' and v_stage not in ('LEAGUE_STAGE','GROUP_STAGE','REGULAR_SEASON','') then
      v_rd := case v_stage when 'PLAYOFFS' then 'Play-off' when 'LAST_16' then 'Round of 16' when 'QUARTER_FINALS' then 'Quarter-final'
                           when 'SEMI_FINALS' then 'Semi-final' when 'FINAL' then 'Final' else initcap(replace(v_stage,'_',' ')) end;
      if v_stage <> 'FINAL' then
        select count(*) + 1 into v_leg from matches mm
         where mm.comp = 'UCL' and mm.rd like v_rd || '%' and mm.ko < v_utc
           and ((mm.home = _team_name(an, ash) and mm.away = _team_name(hn, hs)) or (mm.home = _team_name(hn, hs) and mm.away = _team_name(an, ash)));
        v_rd := v_rd || ' · leg ' || v_leg;
      end if;
      mid := 'ucl-fd-' || v_fd;
      insert into matches (id, comp, home, away, ko, tbc, rd, fd_id)
      values (mid, 'UCL', _team_name(hn, hs), _team_name(an, ash), v_utc, v_status <> 'TIMED', v_rd, v_fd)
      on conflict (id) do nothing;
      n_add := n_add + 1;
    end if;

    if mid is null then
      if v_first is null or v_utc >= v_first - interval '1 day' then n_un := n_un + 1; end if;  -- older games: not ours
      continue;
    end if;
    select * into m from matches where id = mid;

    -- game started (or finished) earlier than our list said: lock it at the real kick-off
    if v_utc <= now() and m.ko > v_utc and v_status not in ('POSTPONED','CANCELLED','SUSPENDED') then
      update matches set ko = v_utc, tbc = false, pd = null where id = mid;
      delete from picks where match_id = mid and saved_at >= v_utc;
      n_ko := n_ko + 1;
      m.ko := v_utc;
    end if;

    -- confirmed kick-off time (only for games that haven't started)
    if v_status = 'TIMED' and v_utc > now() and (m.ko is distinct from v_utc or m.tbc) then
      update matches set ko = v_utc, tbc = false, pd = null where id = mid;
      n_ko := n_ko + 1;
    -- moved to a different date, time not fixed yet
    elsif v_status = 'SCHEDULED' and v_utc > now() and m.tbc
          and (v_utc at time zone 'UTC')::date is distinct from m.pd and abs(extract(epoch from (m.ko - v_utc))) > 2*86400 then
      update matches set ko = v_utc, pd = (v_utc at time zone 'UTC')::date where id = mid;
      n_ko := n_ko + 1;
    end if;

    -- final score after 90 minutes (extra time and penalties are ignored); never overwrites a score you entered
    if v_status in ('FINISHED','AWARDED') and m.home_score is null then
      sc := case when x->'score' ? 'regularTime' and (x->'score'->>'duration') <> 'REGULAR' then x->'score'->'regularTime' else x->'score'->'fullTime' end;
      g_h := coalesce(sc->>'home', sc->>'homeTeam')::int; g_a := coalesce(sc->>'away', sc->>'awayTeam')::int;
      if g_h is not null and g_a is not null then
        update matches set home_score = g_h, away_score = g_a where id = mid;
        n_res := n_res + 1;
      end if;
    end if;
  end loop;
  return json_build_object('results', n_res, 'kickoffs', n_ko, 'added', n_add, 'unmatched', n_un);
end $$;

revoke execute on function public.sync_apply(jsonb,text) from public, anon, authenticated;

-- Re-read the last downloads now, so you don't wait for the next run.
update public.sync_requests set done = false where created > now() - interval '3 hours';
select public.sync_tick();
select * from public.sync_log order by at desc limit 3;
