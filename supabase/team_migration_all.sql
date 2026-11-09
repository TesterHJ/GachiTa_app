-- ===== 202610050000_common_baseline.sql =====
-- 같이타(GachiTa) shared common baseline. Fresh projects only; no seed data.
begin;
create schema if not exists companion_private;
revoke all on schema companion_private from public, anon, authenticated;
grant usage on schema companion_private to authenticated, service_role;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null check (length(btrim(display_name)) > 0),
  created_at timestamptz not null default now()
);
create table if not exists public.rides (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references public.profiles(id) on delete restrict,
  origin_name text not null check (length(btrim(origin_name)) > 0),
  destination_name text not null check (length(btrim(destination_name)) > 0),
  condition_text text not null default '',
  capacity integer not null check (capacity > 0),
  departure_at timestamptz not null,
  departed_at timestamptz,
  ended_at timestamptz,
  status text not null default 'recruiting'
    check (status in ('recruiting', 'full', 'completed', 'cancelled'))
);
create index if not exists rides_host_idx on public.rides(host_id);

create table if not exists public.ride_memberships (
  ride_id uuid not null references public.rides(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'approved', 'reject')),
  boarded_at timestamptz,
  no_show boolean not null default false,
  primary key (ride_id, user_id)
);
create index if not exists ride_memberships_user_idx on public.ride_memberships(user_id);

alter table public.profiles enable row level security;
alter table public.rides enable row level security;
alter table public.ride_memberships enable row level security;

revoke all on public.profiles, public.rides, public.ride_memberships
  from public, anon, authenticated;
grant select (id, display_name) on public.profiles to authenticated;
grant select on public.rides, public.ride_memberships to authenticated;
grant all on public.profiles, public.rides, public.ride_memberships to service_role;

-- Non-exposed helper avoids recursive membership RLS. It only returns a boolean.
create or replace function companion_private.can_read_ride(p_ride_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and exists (
    select 1 from public.rides r where r.id = p_ride_id and (
      r.status in ('recruiting', 'full') or r.host_id = auth.uid()
      or exists (select 1 from public.ride_memberships m
        where m.ride_id = r.id and m.user_id = auth.uid() and m.status = 'approved')
    )
  );
$$;
revoke all on function companion_private.can_read_ride(uuid) from public, anon, authenticated, service_role;
grant execute on function companion_private.can_read_ride(uuid) to authenticated;

drop policy if exists profiles_read_authenticated on public.profiles;
drop policy if exists profiles_read_self on public.profiles;
create policy profiles_read_self on public.profiles
  for select to authenticated using (id = (select auth.uid()));
drop policy if exists rides_read_authenticated on public.rides;
drop policy if exists rides_read_visible on public.rides;
create policy rides_read_visible on public.rides
  for select to authenticated using (companion_private.can_read_ride(id));
drop policy if exists memberships_read_visible on public.ride_memberships;
drop policy if exists memberships_read_self on public.ride_memberships;
create policy memberships_read_self on public.ride_memberships
  for select to authenticated using (user_id = (select auth.uid()));

-- Profiles, host membership, approval/rejection, boarding, no-show and completion are
-- provisioned by trusted server flows. No signup/join RPC is supplied here.
-- The project's automatic-RLS event hook is not an application endpoint.
do $$ begin
  if to_regprocedure('public.rls_auto_enable()') is not null then
    revoke all on function public.rls_auto_enable() from public, anon, authenticated, service_role;
  end if;
end $$;
-- Core identity reads work without the F-07/F-08/F-10 module.
create or replace function companion_private.can_read_user(p_target_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and exists(select 1 from public.profiles where id=p_target_id)
    and (p_target_id=auth.uid()
      or exists(select 1 from public.rides r where r.host_id=p_target_id and companion_private.can_read_ride(r.id))
      or exists(select 1 from public.ride_memberships m join public.rides r on r.id=m.ride_id
        where m.user_id=p_target_id and ((m.status='approved' and companion_private.can_read_ride(r.id))
          or (m.status='pending' and r.host_id=auth.uid()))));
$$;
create or replace function companion_private.user_summaries(p_user_ids uuid[])
returns table(id uuid, display_name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_user_ids is null or cardinality(p_user_ids)>100 or array_position(p_user_ids,null) is not null then
    raise exception 'user_invalid';
  end if;
  if exists(select 1 from unnest(p_user_ids) requested(id) where not companion_private.can_read_user(requested.id)) then
    raise insufficient_privilege;
  end if;
  return query select p.id,p.display_name from public.profiles p where p.id=any(p_user_ids);
end $$;
create or replace function public.get_user_summaries(p_user_ids uuid[])
returns table(id uuid, display_name text)
language sql stable security invoker set search_path = '' as $$
  select * from companion_private.user_summaries(p_user_ids);
$$;
-- The marker is created last by the optional, atomic feature migration.
-- Missing marker is distinct from network, authentication and permission errors.
create or replace function public.get_gachita_capabilities() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('f07_f08_f10',to_regprocedure('public.companion_module_version()') is not null);
$$;
-- Approved roster is presentation data only, not boarding/no-show/history rows.
create or replace function companion_private.ride_profiles(p_ride_ids uuid[])
returns table(ride_id uuid, user_id uuid, display_name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_ride_ids is null or cardinality(p_ride_ids)>100 or array_position(p_ride_ids,null) is not null then
    raise exception 'ride_invalid';
  end if;
  if exists (select 1 from unnest(p_ride_ids) requested(ride_id)
    where not companion_private.can_read_ride(requested.ride_id)) then raise insufficient_privilege; end if;
  return query select m.ride_id,p.id,p.display_name
    from public.ride_memberships m join public.profiles p on p.id=m.user_id
    where m.ride_id=any(p_ride_ids) and m.status='approved';
end $$;
create or replace function public.list_ride_profiles(p_ride_ids uuid[])
returns table(ride_id uuid, user_id uuid, display_name text)
language sql stable security invoker set search_path = '' as $$
  select * from companion_private.ride_profiles(p_ride_ids);
$$;


create or replace function companion_private.list_ride_applicants(p_ride_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists(select 1 from public.rides where id=p_ride_id and host_id=auth.uid()) then
    raise exception 'host_only';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'display_name',p.display_name) order by p.display_name,p.id),'[]'::jsonb)
    from public.ride_memberships m join public.profiles p on p.id=m.user_id where m.ride_id=p_ride_id and m.status='pending');
end $$;



-- Public RPCs retain caller identity; guarded implementations are not exposed.
create or replace function public.list_ride_applicants(p_ride_id uuid) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select companion_private.list_ride_applicants(p_ride_id);
$$;
revoke all on function companion_private.list_ride_applicants(uuid) from public, anon, authenticated, service_role;
grant execute on function companion_private.list_ride_applicants(uuid) to authenticated;
revoke all on function companion_private.can_read_user(uuid), companion_private.user_summaries(uuid[]),
  companion_private.ride_profiles(uuid[]), public.get_user_summaries(uuid[]), public.list_ride_profiles(uuid[]),
  public.list_ride_applicants(uuid), public.get_gachita_capabilities()
  from public, anon, authenticated, service_role;
grant execute on function companion_private.user_summaries(uuid[]), companion_private.ride_profiles(uuid[]),
  public.get_user_summaries(uuid[]), public.list_ride_profiles(uuid[]), public.list_ride_applicants(uuid),
  public.get_gachita_capabilities() to authenticated;
commit;

-- ===== 202610050001_f07_f08_f10.sql =====
-- F-07 profile/rating, F-08 keyword notifications/FCM, F-10 blocking.
-- Apply once after common_baseline. No seed data; all feature SQL is atomic.
begin;
create schema if not exists companion_private;
revoke all on schema companion_private from public, anon, authenticated;
grant usage on schema companion_private to authenticated;

-- Fail early instead of silently creating a conflicting common schema.
do $$ begin
  perform id, display_name from public.profiles limit 0;
  perform id, host_id, origin_name, destination_name, condition_text, capacity,
    departure_at, departed_at, ended_at, status from public.rides limit 0;
  perform ride_id, user_id, status, boarded_at, no_show from public.ride_memberships limit 0;
end $$;

-- Bounded PNG structure, not a server-side pixel decoder. Only core chunks are
-- retained: no EXIF/text, palette, animation or hidden trailing payload.
create or replace function companion_private.valid_profile_photo(p_bytes bytea) returns boolean
language plpgsql immutable set search_path = '' as $$
declare v_size integer; v_offset integer := 8; v_length bigint; v_end bigint;
  v_type bytea; v_width bigint; v_height bigint; v_data boolean := false;
begin
  if p_bytes is null then return true; end if;
  v_size := octet_length(p_bytes);
  if v_size<45 or v_size>65536 or substring(p_bytes from 1 for 8)<>decode('89504e470d0a1a0a','hex') then return false; end if;
  v_width := get_byte(p_bytes,16)::bigint*16777216 + get_byte(p_bytes,17)*65536 + get_byte(p_bytes,18)*256 + get_byte(p_bytes,19);
  v_height := get_byte(p_bytes,20)::bigint*16777216 + get_byte(p_bytes,21)*65536 + get_byte(p_bytes,22)*256 + get_byte(p_bytes,23);
  if v_width not between 1 and 256 or v_height not between 1 and 256
    or get_byte(p_bytes,24)<>8 or get_byte(p_bytes,25) not in (2,6)
    or get_byte(p_bytes,26)<>0 or get_byte(p_bytes,27)<>0 or get_byte(p_bytes,28)<>0 then return false; end if;
  while v_offset+12<=v_size loop
    v_length := get_byte(p_bytes,v_offset)::bigint*16777216 + get_byte(p_bytes,v_offset+1)*65536
      + get_byte(p_bytes,v_offset+2)*256 + get_byte(p_bytes,v_offset+3);
    v_end := v_offset+v_length+12;
    if v_end>v_size then return false; end if;
    v_type := substring(p_bytes from v_offset+5 for 4);
    if v_offset=8 then
      if v_type<>decode('49484452','hex') or v_length<>13 then return false; end if;
    elsif v_type=decode('49444154','hex') then
      v_data := v_data or v_length>0;
    elsif v_type=decode('49454e44','hex') then
      return v_length=0 and v_end=v_size and v_data;
    else return false;
    end if;
    v_offset := v_end::integer;
  end loop;
  return false;
end $$;
revoke all on function companion_private.valid_profile_photo(bytea) from public, anon, authenticated, service_role;
grant execute on function companion_private.valid_profile_photo(bytea) to service_role;


alter table public.profiles add column if not exists profile_photo bytea;
alter table public.profiles drop constraint if exists profiles_photo_valid;
alter table public.profiles add constraint profiles_photo_valid
  check (companion_private.valid_profile_photo(profile_photo));


grant select (profile_photo) on public.profiles to authenticated;

create table if not exists public.ratings (
  id uuid primary key default gen_random_uuid(),
  ride_id uuid not null references public.rides(id) on delete restrict,
  reviewer_id uuid not null references public.profiles(id) on delete cascade,
  target_id uuid not null references public.profiles(id) on delete cascade,
  half_units smallint not null check (half_units between 1 and 10),
  created_at timestamptz not null default now(),
  unique(ride_id, reviewer_id, target_id), check(reviewer_id <> target_id)
);
create index if not exists ratings_target_idx on public.ratings(target_id);
create index if not exists ratings_reviewer_idx on public.ratings(reviewer_id);

create table if not exists public.profile_stats (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  rating_count integer not null default 0 check(rating_count >= 0),
  average_rating numeric(4,2) check(average_rating between 0.5 and 5.0),
  participation_count integer not null default 0 check(participation_count >= 0),
  no_show_count integer not null default 0 check(no_show_count >= 0),
  refreshed_at timestamptz not null default now()
);
create table if not exists public.user_keywords (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  text text not null check(text <> ''),
  normalized_text text not null check(normalized_text = lower(text)),
  enabled boolean not null default true,
  created_at timestamptz not null default now(),
  unique(user_id, normalized_text)
);
alter table public.user_keywords add column if not exists enabled boolean not null default true;
create table if not exists public.notification_preferences (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  keyword_enabled boolean not null default true
);
create table if not exists public.user_blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(blocker_id, blocked_id), check(blocker_id <> blocked_id)
);
create index if not exists user_blocks_blocked_idx on public.user_blocks(blocked_id);
create table if not exists public.keyword_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  ride_id uuid not null references public.rides(id) on delete cascade,
  title text not null, body text not null,
  created_at timestamptz not null default now(), read_at timestamptz,
  unique(user_id, ride_id)
);
create index if not exists keyword_notifications_inbox_idx on public.keyword_notifications(user_id, created_at desc);
create index if not exists keyword_notifications_ride_idx on public.keyword_notifications(ride_id);
create table if not exists public.device_tokens (
  token text primary key check(length(token) > 0),
  user_id uuid not null references public.profiles(id) on delete cascade,
  platform text not null default 'android' check(platform = 'android'),
  updated_at timestamptz not null default now()
);
create index if not exists device_tokens_user_idx on public.device_tokens(user_id);
create table if not exists public.keyword_push_jobs (
  notification_id uuid primary key references public.keyword_notifications(id) on delete cascade,
  status text not null default 'pending' check(status in ('pending','processing','sent','skipped','failed')),
  attempts integer not null default 0,
  available_at timestamptz not null default now(), locked_at timestamptz, lease_id uuid,
  last_error text
);
create table if not exists public.keyword_push_deliveries (
  notification_id uuid not null references public.keyword_notifications(id) on delete cascade,
  token text not null,
  status text not null default 'pending' check(status in ('pending','sent','skipped')),
  primary key(notification_id, token)
);

alter table public.ratings enable row level security;
alter table public.profile_stats enable row level security;
alter table public.user_keywords enable row level security;
alter table public.notification_preferences enable row level security;
alter table public.user_blocks enable row level security;
alter table public.keyword_notifications enable row level security;
alter table public.device_tokens enable row level security;
alter table public.keyword_push_jobs enable row level security;
alter table public.keyword_push_deliveries enable row level security;

-- No client mutation of ratings, aggregates, notifications or dispatch state.
revoke all on public.ratings, public.profile_stats, public.user_keywords,
  public.notification_preferences, public.user_blocks, public.keyword_notifications,
  public.device_tokens, public.keyword_push_jobs, public.keyword_push_deliveries
  from public, anon, authenticated;
grant select on public.ratings, public.keyword_notifications to authenticated;
grant select (user_id, rating_count, average_rating, participation_count, no_show_count, refreshed_at)
  on public.profile_stats to authenticated;
grant select, delete on public.user_keywords, public.user_blocks, public.device_tokens to authenticated;
grant update (enabled) on public.user_keywords to authenticated;
grant select, insert, update on public.notification_preferences to authenticated;
grant all on public.ratings, public.profile_stats, public.user_keywords,
  public.notification_preferences, public.user_blocks, public.keyword_notifications,
  public.device_tokens, public.keyword_push_jobs, public.keyword_push_deliveries to service_role;

drop policy if exists ratings_mine on public.ratings;
create policy ratings_mine on public.ratings for select to authenticated using(reviewer_id = (select auth.uid()));
drop policy if exists stats_public_to_members on public.profile_stats;
drop policy if exists stats_read_self on public.profile_stats;
create policy stats_read_self on public.profile_stats for select to authenticated using(user_id = (select auth.uid()));
drop policy if exists keywords_mine_select on public.user_keywords;
create policy keywords_mine_select on public.user_keywords for select to authenticated using(user_id = (select auth.uid()));
drop policy if exists keywords_mine_delete on public.user_keywords;
create policy keywords_mine_delete on public.user_keywords for delete to authenticated using(user_id = (select auth.uid()));
drop policy if exists keywords_mine_update on public.user_keywords;
create policy keywords_mine_update on public.user_keywords for update to authenticated
  using(user_id = (select auth.uid())) with check(user_id = (select auth.uid()));
drop policy if exists preferences_mine on public.notification_preferences;
create policy preferences_mine on public.notification_preferences for all to authenticated
  using(user_id = (select auth.uid())) with check(user_id = (select auth.uid()));
drop policy if exists blocks_mine_select on public.user_blocks;
create policy blocks_mine_select on public.user_blocks for select to authenticated using(blocker_id = (select auth.uid()));
drop policy if exists blocks_mine_delete on public.user_blocks;
create policy blocks_mine_delete on public.user_blocks for delete to authenticated using(blocker_id = (select auth.uid()));
drop policy if exists notices_mine on public.keyword_notifications;
create policy notices_mine on public.keyword_notifications for select to authenticated using(user_id = (select auth.uid()));
drop policy if exists tokens_mine_select on public.device_tokens;
create policy tokens_mine_select on public.device_tokens for select to authenticated using(user_id = (select auth.uid()));
drop policy if exists tokens_mine_delete on public.device_tokens;
create policy tokens_mine_delete on public.device_tokens for delete to authenticated using(user_id = (select auth.uid()));
-- Push tables deliberately have no authenticated policies.

-- Profile disclosure is limited to a visible ride, host's own applicants,
-- the caller's block list, or the caller. Never accepts a caller-supplied viewer.
create or replace function companion_private.can_read_profile(p_target_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and exists (select 1 from public.profiles p where p.id=p_target_id)
    and (p_target_id=auth.uid()
      or exists (select 1 from public.rides r where r.host_id=p_target_id
        and companion_private.can_read_ride(r.id))
      or exists (select 1 from public.ride_memberships m join public.rides r on r.id=m.ride_id
        where m.user_id=p_target_id and ((m.status='approved' and companion_private.can_read_ride(r.id))
          or (m.status='pending' and r.host_id=auth.uid())))
      or exists (select 1 from public.user_blocks b where b.blocker_id=auth.uid() and b.blocked_id=p_target_id));
$$;

-- Recreate only the profile summary functions, without CASCADE.
drop function if exists public.get_profile_summaries(uuid[]);
drop function if exists companion_private.profile_summaries(uuid[]);
create or replace function companion_private.profile_summaries(p_user_ids uuid[])
returns table(id uuid, display_name text, photo_base64 text, average_rating numeric,
  participation_count integer, no_show_count integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_user_ids is null or cardinality(p_user_ids)>20 or array_position(p_user_ids,null) is not null then
    raise exception 'profile_invalid';
  end if;
  if exists (select 1 from unnest(p_user_ids) requested(user_id)
    where not companion_private.can_read_profile(requested.user_id)) then raise insufficient_privilege; end if;
  return query select p.id,p.display_name,replace(encode(p.profile_photo,'base64'),E'\n',''),
    case when s.rating_count>=3 then s.average_rating else null end,
    coalesce(s.participation_count,0),coalesce(s.no_show_count,0)
    from public.profiles p left join public.profile_stats s on s.user_id=p.id
    where p.id=any(p_user_ids);
end $$;
create or replace function public.get_profile_summaries(p_user_ids uuid[])
returns table(id uuid, display_name text, photo_base64 text, average_rating numeric,
  participation_count integer, no_show_count integer)
language sql stable security invoker set search_path = '' as $$
  select * from companion_private.profile_summaries(p_user_ids);
$$;

create or replace function companion_private.set_my_profile_photo(p_photo_base64 text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_photo bytea;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_photo_base64 is not null then
    if length(p_photo_base64)>87384 or p_photo_base64 !~ '^[A-Za-z0-9+/]*={0,2}$' then raise exception 'photo_invalid'; end if;
    begin
      v_photo := decode(p_photo_base64,'base64');
    exception when invalid_parameter_value then raise exception 'photo_invalid'; end;
    if not companion_private.valid_profile_photo(v_photo) then raise exception 'photo_invalid'; end if;
  end if;
  update public.profiles set profile_photo=v_photo where id=auth.uid();
  if not found then raise exception 'profile_missing'; end if;
end $$;
create or replace function public.set_my_profile_photo(p_photo_base64 text) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.set_my_profile_photo(p_photo_base64);
$$;
revoke all on function companion_private.set_my_profile_photo(text), public.set_my_profile_photo(text)
  from public, anon, authenticated, service_role;
grant execute on function companion_private.set_my_profile_photo(text), public.set_my_profile_photo(text) to authenticated;

revoke all on function companion_private.can_read_profile(uuid), companion_private.profile_summaries(uuid[]),
  public.get_profile_summaries(uuid[]) from public, anon, authenticated, service_role;
grant execute on function companion_private.profile_summaries(uuid[]), public.get_profile_summaries(uuid[]) to authenticated;

-- Same outer whitespace characters as Dart String.trim(), including Unicode spaces.
create or replace function companion_private.trim_keyword(p_text text) returns text
language sql immutable strict set search_path = '' as $$
  select btrim(p_text, E' \t\n\r\f' || chr(11) || chr(133) || chr(160) || chr(5760) ||
    chr(8192) || chr(8193) || chr(8194) || chr(8195) || chr(8196) || chr(8197) ||
    chr(8198) || chr(8199) || chr(8200) || chr(8201) || chr(8202) || chr(8232) ||
    chr(8233) || chr(8239) || chr(8287) || chr(12288) || chr(65279));
$$;
create or replace function companion_private.add_keyword(p_text text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_text text := companion_private.trim_keyword(p_text);
begin
  if v_user is null then raise insufficient_privilege; end if;
  if v_text is null or v_text = '' then raise exception 'keyword_empty'; end if;
  perform pg_advisory_xact_lock(hashtextextended('keywords/' || v_user::text, 0));
  if exists(select 1 from public.user_keywords where user_id = v_user and normalized_text = lower(v_text)) then
    raise unique_violation using message = 'keyword_duplicate';
  end if;
  if (select count(*) from public.user_keywords where user_id = v_user) >= 5 then raise exception 'keyword_limit'; end if;
  insert into public.user_keywords(user_id,text,normalized_text) values(v_user,v_text,lower(v_text));
end $$;

create or replace function companion_private.block_user(p_target_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_target_id = auth.uid() then raise exception 'self_block'; end if;
  if not companion_private.can_read_profile(p_target_id) then raise insufficient_privilege; end if;
  insert into public.user_blocks(blocker_id,blocked_id) values(auth.uid(),p_target_id) on conflict do nothing;
end $$;
create or replace function companion_private.list_my_blocks() returns jsonb language plpgsql stable
security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'display_name',p.display_name) order by p.display_name,p.id),'[]'::jsonb)
    from public.user_blocks b join public.profiles p on p.id=b.blocked_id where b.blocker_id=auth.uid());
end $$;
create or replace function companion_private.blocked_ride_participants(p_ride_id uuid) returns jsonb language plpgsql stable
security definer set search_path = '' as $$
begin
  if not companion_private.can_read_ride(p_ride_id) then raise insufficient_privilege; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'display_name',p.display_name) order by p.display_name,p.id),'[]'::jsonb)
    from public.user_blocks b join public.ride_memberships m on m.user_id=b.blocked_id
      join public.profiles p on p.id=m.user_id
    where b.blocker_id=auth.uid() and m.ride_id=p_ride_id and m.status='approved');
end $$;
create or replace function companion_private.list_rating_tasks() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(task order by ended_at desc),'[]'::jsonb) from (
    select r.ended_at, jsonb_build_object(
      'ride', jsonb_build_object('id',r.id,'host',jsonb_build_object('id',h.id,'display_name',h.display_name),
        'origin_name',r.origin_name,'destination_name',r.destination_name,'condition_text',r.condition_text,
        'capacity',r.capacity,'departure_at',r.departure_at,'departed_at',r.departed_at,'ended_at',r.ended_at,
        'status',r.status,'members','[]'::jsonb),
      'targets', (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'display_name',p.display_name) order by p.display_name,p.id),'[]'::jsonb)
        from public.ride_memberships m join public.profiles p on p.id=m.user_id
        where m.ride_id=r.id and m.user_id<>auth.uid() and m.status='approved' and m.boarded_at is not null and not m.no_show),
      'submitted_user_ids', (select coalesce(jsonb_agg(t.target_id),'[]'::jsonb) from public.ratings t where t.ride_id=r.id and t.reviewer_id=auth.uid())
    ) as task
    from public.rides r join public.profiles h on h.id=r.host_id
    where auth.uid() is not null and r.status='completed' and r.departed_at is not null and r.ended_at is not null
      and exists(select 1 from public.ride_memberships m where m.ride_id=r.id and m.user_id=auth.uid()
        and m.status='approved' and m.boarded_at is not null and not m.no_show)
    order by r.ended_at desc limit 100
  ) tasks;
$$;

create or replace function companion_private.submit_ratings(p_ride_id uuid, p_inputs jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype; v_item jsonb;
  v_target uuid; v_score smallint; v_existing smallint; v_block boolean;
begin
  if v_user is null then raise insufficient_privilege; end if;
  if jsonb_typeof(p_inputs) is distinct from 'array' then raise exception 'rating_invalid'; end if;
  if jsonb_array_length(p_inputs)=0 then raise exception 'rating_invalid'; end if;
  if exists(select 1 from jsonb_array_elements(p_inputs) i group by i->>'target_id' having count(*)>1) then raise exception 'rating_invalid'; end if;
  perform pg_advisory_xact_lock(hashtextextended('ratings/' || p_ride_id::text || '/' || v_user::text,0));
  select * into v_ride from public.rides where id=p_ride_id for share;
  if not found or v_ride.status <> 'completed' or v_ride.departed_at is null or v_ride.ended_at is null
    or clock_timestamp()<v_ride.ended_at or clock_timestamp()>=v_ride.ended_at+interval '3 days' then raise exception 'rating_closed'; end if;
  if not exists(select 1 from public.ride_memberships where ride_id=p_ride_id and user_id=v_user
    and status='approved' and boarded_at is not null and not no_show) then raise exception 'rating_ineligible'; end if;
  for v_item in select value from jsonb_array_elements(p_inputs) loop
    begin
      v_target := (v_item->>'target_id')::uuid;
      if jsonb_typeof(v_item->'half_units') is distinct from 'number' or (v_item->>'half_units') !~ '^[0-9]+$' then raise exception 'rating_invalid'; end if;
      v_score := (v_item->>'half_units')::smallint;
      if v_item ? 'block' and jsonb_typeof(v_item->'block') is distinct from 'boolean' then raise exception 'rating_invalid'; end if;
      v_block := coalesce((v_item->>'block')::boolean,false);
    exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'rating_invalid'; end;
    if v_target is null or v_target=v_user or v_score not between 1 and 10 then raise exception 'rating_invalid'; end if;
    if not exists(select 1 from public.ride_memberships where ride_id=p_ride_id and user_id=v_target
      and status='approved' and boarded_at is not null and not no_show) then raise exception 'rating_ineligible'; end if;
    select half_units into v_existing from public.ratings where ride_id=p_ride_id and reviewer_id=v_user and target_id=v_target;
    if found then
      if v_existing<>v_score then raise exception 'rating_immutable'; end if;
      -- Identical retry does not repeat optional block side effects.
    else
      insert into public.ratings(ride_id,reviewer_id,target_id,half_units) values(p_ride_id,v_user,v_target,v_score);
      if v_block then perform public.block_user(v_target); end if;
    end if;
  end loop;
end $$;

create or replace function companion_private.mark_keyword_notice_read(p_notice_id uuid) returns void
language sql security definer set search_path = '' as $$
  update public.keyword_notifications set read_at=coalesce(read_at,clock_timestamp()) where id=p_notice_id and user_id=auth.uid();
$$;
create or replace function companion_private.register_device_token(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_token is null or p_token='' then raise exception 'token_empty'; end if;
  insert into public.device_tokens(token,user_id) values(p_token,auth.uid())
    on conflict(token) do update set user_id=excluded.user_id, updated_at=clock_timestamp();
end $$;

create or replace function companion_private.match_new_ride() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status<>'recruiting' then return new; end if;
  with new_notices as (
    insert into public.keyword_notifications(user_id,ride_id,title,body)
    select distinct k.user_id,new.id,'키워드가 포함된 새 팟이 있어요',new.origin_name || ' → ' || new.destination_name
    from public.user_keywords k left join public.notification_preferences pref on pref.user_id=k.user_id
    where k.enabled and k.user_id<>new.host_id and coalesce(pref.keyword_enabled,true)
      and not exists(select 1 from public.user_blocks b where b.blocker_id=k.user_id and b.blocked_id=new.host_id)
      and (strpos(lower(coalesce(new.origin_name,'')),k.normalized_text)>0
        or strpos(lower(coalesce(new.destination_name,'')),k.normalized_text)>0
        or strpos(lower(coalesce(new.condition_text,'')),k.normalized_text)>0)
    on conflict(user_id,ride_id) do nothing returning id
  ) insert into public.keyword_push_jobs(notification_id) select id from new_notices on conflict do nothing;
  return new;
end $$;
drop trigger if exists match_ride_keywords on public.rides;
create trigger match_ride_keywords after insert on public.rides for each row execute function companion_private.match_new_ride();

-- Consistent daily snapshot: sent ratings never contribute to sender's average.
create or replace function public.refresh_profile_stats() returns void
language sql security definer set search_path = '' as $$
  insert into public.profile_stats(user_id,rating_count,average_rating,participation_count,no_show_count,refreshed_at)
  select p.id, coalesce(a.n,0), a.average,
    coalesce(m.participations,0),coalesce(m.no_shows,0),statement_timestamp()
  from public.profiles p
  left join (select target_id,count(*)::integer n,round(avg(half_units::numeric/2),1) average from public.ratings group by target_id) a on a.target_id=p.id
  left join (select member.user_id,
    count(distinct r.id) filter(where r.departed_at is not null and member.status='approved')::integer participations,
    count(distinct r.id) filter(where member.status='approved' and member.no_show)::integer no_shows
    from public.ride_memberships member join public.rides r on r.id=member.ride_id group by member.user_id) m on m.user_id=p.id
  on conflict(user_id) do update set rating_count=excluded.rating_count,average_rating=excluded.average_rating,
    participation_count=excluded.participation_count,no_show_count=excluded.no_show_count,refreshed_at=excluded.refreshed_at;
$$;

create or replace function public.claim_keyword_push_jobs(p_limit integer default 20)
returns setof public.keyword_push_jobs language sql security definer set search_path = '' as $$
  with candidates as (
    select notification_id from public.keyword_push_jobs
    where (status='pending' and available_at<=clock_timestamp())
      or (status='processing' and locked_at<clock_timestamp()-interval '5 minutes')
    order by available_at limit greatest(1,least(p_limit,50)) for update skip locked
  ) update public.keyword_push_jobs j set status='processing',locked_at=clock_timestamp(),
      lease_id=gen_random_uuid(),attempts=j.attempts+1
    from candidates c where j.notification_id=c.notification_id returning j.*;
$$;


-- Public RPCs retain caller identity; guarded implementations are not exposed.
create or replace function public.add_keyword(p_text text) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.add_keyword(p_text);
$$;
revoke all on function companion_private.add_keyword(text) from public, anon, authenticated, service_role;
grant execute on function companion_private.add_keyword(text) to authenticated;

create or replace function public.block_user(p_target_id uuid) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.block_user(p_target_id);
$$;
revoke all on function companion_private.block_user(uuid) from public, anon, authenticated, service_role;
grant execute on function companion_private.block_user(uuid) to authenticated;

create or replace function public.list_my_blocks() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select companion_private.list_my_blocks();
$$;
revoke all on function companion_private.list_my_blocks() from public, anon, authenticated, service_role;
grant execute on function companion_private.list_my_blocks() to authenticated;

create or replace function public.blocked_ride_participants(p_ride_id uuid) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select companion_private.blocked_ride_participants(p_ride_id);
$$;
revoke all on function companion_private.blocked_ride_participants(uuid) from public, anon, authenticated, service_role;
grant execute on function companion_private.blocked_ride_participants(uuid) to authenticated;

create or replace function public.list_rating_tasks() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select companion_private.list_rating_tasks();
$$;
revoke all on function companion_private.list_rating_tasks() from public, anon, authenticated, service_role;
grant execute on function companion_private.list_rating_tasks() to authenticated;

create or replace function public.submit_ratings(p_ride_id uuid, p_inputs jsonb) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.submit_ratings(p_ride_id,p_inputs);
$$;
revoke all on function companion_private.submit_ratings(uuid,jsonb) from public, anon, authenticated, service_role;
grant execute on function companion_private.submit_ratings(uuid,jsonb) to authenticated;

create or replace function public.mark_keyword_notice_read(p_notice_id uuid) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.mark_keyword_notice_read(p_notice_id);
$$;
revoke all on function companion_private.mark_keyword_notice_read(uuid) from public, anon, authenticated, service_role;
grant execute on function companion_private.mark_keyword_notice_read(uuid) to authenticated;

create or replace function public.register_device_token(p_token text) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.register_device_token(p_token);
$$;
revoke all on function companion_private.register_device_token(text) from public, anon, authenticated, service_role;
grant execute on function companion_private.register_device_token(text) to authenticated;
-- Remove PostgreSQL's default PUBLIC execute grant on EVERY entry point.
revoke all on function companion_private.trim_keyword(text), companion_private.match_new_ride() from public, anon, authenticated;
revoke all on function public.add_keyword(text), public.block_user(uuid), public.list_my_blocks(),
  public.blocked_ride_participants(uuid), public.list_rating_tasks(),
  public.submit_ratings(uuid,jsonb), public.mark_keyword_notice_read(uuid), public.register_device_token(text),
  public.refresh_profile_stats(), public.claim_keyword_push_jobs(integer) from public, anon, authenticated;
grant execute on function public.add_keyword(text), public.block_user(uuid), public.list_my_blocks(),
  public.blocked_ride_participants(uuid), public.list_rating_tasks(),
  public.submit_ratings(uuid,jsonb), public.mark_keyword_notice_read(uuid), public.register_device_token(text) to authenticated;
grant execute on function public.refresh_profile_stats(), public.claim_keyword_push_jobs(integer) to service_role;
-- F-07 daily snapshot: 15:00 GMT/UTC = next day 00:00 Asia/Seoul.
create extension if not exists pg_cron;
do $$ begin
  if coalesce(current_setting('cron.timezone',true),'GMT') not in ('GMT','UTC','Etc/UTC') then
    raise exception 'cron.timezone must be UTC/GMT for the documented Asia/Seoul schedule';
  end if;
end $$;
select cron.schedule('gachita-daily-profile-stats','0 15 * * *','select public.refresh_profile_stats();');
select public.refresh_profile_stats();
create or replace function public.companion_module_version() returns integer
language sql stable security invoker set search_path = '' as $$ select 1; $$;
revoke all on function public.companion_module_version() from public, anon, authenticated, service_role;
grant execute on function public.companion_module_version() to authenticated;
commit;

-- ===== 202610110000_f01_signup.sql =====
-- F-01 signup/login: school-email-only accounts and profile provisioning.
-- Apply after common_baseline. The app verifies a 6-digit email OTP (Supabase Auth),
-- sets a password, then calls f01_complete_signup to create its own profiles row.
-- Nickname is stored in profiles.display_name (common baseline field).
-- School domains: a.ut.ac.kr (students) and ut.ac.kr (staff)
-- (keep in sync with lib/features/auth/auth_config.dart).
begin;
create schema if not exists companion_private;
revoke all on schema companion_private from public, anon, authenticated;
grant usage on schema companion_private to authenticated;

-- Fail early if the common baseline is missing.
do $$ begin
  perform id, display_name from public.profiles limit 0;
end $$;

-- 1. Server-side guard: only school email addresses can become Auth users.
--    To create a non-school test user from the dashboard, temporarily run
--    alter table auth.users disable trigger f01_enforce_school_email;
create or replace function public.f01_enforce_school_email() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.email is null or lower(new.email) !~ '@(a\.)?ut\.ac\.kr$' then
    raise exception 'F01_SCHOOL_EMAIL_ONLY';
  end if;
  return new;
end $$;
revoke all on function public.f01_enforce_school_email() from anon, authenticated;
drop trigger if exists f01_enforce_school_email on auth.users;
create trigger f01_enforce_school_email
  before insert or update of email on auth.users
  for each row execute function public.f01_enforce_school_email();

-- 2. Profile fields for terms consent and case-insensitive unique nickname.
alter table public.profiles add column if not exists terms_version text;
alter table public.profiles add column if not exists terms_agreed_at timestamptz;
create unique index if not exists profiles_display_name_lower_key
  on public.profiles (lower(display_name));

-- 3. Guarded implementations (not exposed).
create or replace function companion_private.f01_nickname_available(p_nickname text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return not exists(select 1 from public.profiles
    where lower(display_name) = lower(btrim(p_nickname)) and id <> auth.uid());
end $$;

create or replace function companion_private.f01_signup_completed() returns boolean
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return exists(select 1 from public.profiles where id = auth.uid());
end $$;

create or replace function companion_private.f01_complete_signup(p_nickname text, p_terms_version text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_nick text := btrim(p_nickname);
begin
  if v_uid is null then raise insufficient_privilege; end if;
  if lower(coalesce(auth.jwt() ->> 'email', '')) !~ '@(a\.)?ut\.ac\.kr$' then
    raise exception 'F01_SCHOOL_EMAIL_ONLY';
  end if;
  if v_nick is null or char_length(v_nick) not between 2 and 10 or v_nick !~ '^[가-힣a-zA-Z0-9]+$' then
    raise exception 'F01_NICKNAME_INVALID';
  end if;
  if coalesce(p_terms_version, '') = '' then raise exception 'F01_TERMS_REQUIRED'; end if;
  begin
    -- Existing rows (e.g. manually provisioned test users) keep their name; only consent is recorded.
    insert into public.profiles(id, display_name, terms_version, terms_agreed_at)
    values (v_uid, v_nick, p_terms_version, clock_timestamp())
    on conflict (id) do update
      set terms_version = excluded.terms_version, terms_agreed_at = excluded.terms_agreed_at;
  exception when unique_violation then
    raise exception 'F01_NICKNAME_TAKEN';
  end;
end $$;

-- 4. Public RPCs retain caller identity; guarded implementations are not exposed.
create or replace function public.f01_nickname_available(p_nickname text) returns boolean
language sql stable security invoker set search_path = '' as $$
  select companion_private.f01_nickname_available(p_nickname);
$$;
create or replace function public.f01_signup_completed() returns boolean
language sql stable security invoker set search_path = '' as $$
  select companion_private.f01_signup_completed();
$$;
create or replace function public.f01_complete_signup(p_nickname text, p_terms_version text) returns void
language sql security invoker set search_path = '' as $$
  select companion_private.f01_complete_signup(p_nickname, p_terms_version);
$$;

revoke all on function companion_private.f01_nickname_available(text), companion_private.f01_signup_completed(),
  companion_private.f01_complete_signup(text, text), public.f01_nickname_available(text),
  public.f01_signup_completed(), public.f01_complete_signup(text, text)
  from public, anon, authenticated, service_role;
grant execute on function companion_private.f01_nickname_available(text), companion_private.f01_signup_completed(),
  companion_private.f01_complete_signup(text, text), public.f01_nickname_available(text),
  public.f01_signup_completed(), public.f01_complete_signup(text, text) to authenticated;
commit;

-- ===== 202610130000_f04_f05_f06.sql =====
-- 같이타(GachiTa) F-04 참여 신청·승인, F-05 그룹 채팅, F-06 출발·도착 확인과 노쇼 처리.
-- Apply after common_baseline. Works with or without f07_f08_f10. No seed data; atomic.
-- Rules follow the 2026-09-21 meeting spec. Adjustable time rules live in
-- companion_private.flow_setting() so the team can change them in one place.
begin;
create schema if not exists companion_private;
revoke all on schema companion_private from public, anon, authenticated;
grant usage on schema companion_private to authenticated;

-- Fail early instead of silently creating a conflicting common schema.
do $$ begin
  perform id, display_name from public.profiles limit 0;
  perform id, host_id, origin_name, destination_name, condition_text, capacity,
    departure_at, departed_at, ended_at, status from public.rides limit 0;
  perform ride_id, user_id, status, boarded_at, no_show from public.ride_memberships limit 0;
end $$;

-- ---------------------------------------------------------------------------
-- Time rules (spec §2.1, F-05, F-06). Change values here only.
-- ---------------------------------------------------------------------------
create or replace function companion_private.flow_setting(p_key text) returns interval
language sql immutable set search_path = '' as $$
  select case p_key
    when 'boarding_opens_before' then interval '0 minutes' -- 출발 확인 창: 출발 시각부터
    when 'absence_timeout'       then interval '10 minutes' -- 미확인자 응답 대기(출발 시각 기준)
    when 'no_boarding_close'     then interval '1 hour'     -- 아무도 탑승 확인 안 하면 노쇼 없이 종료
    when 'auto_arrival'          then interval '3 hours'    -- 출발 처리 후 도착 확인 없으면 자동 종료
    when 'chat_lifetime'         then interval '12 hours'   -- 출발 시각 기준 채팅 삭제
    when 'deletion_warning'      then interval '1 hour'     -- 삭제 전 경고
  end;
$$;
revoke all on function companion_private.flow_setting(text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- F-04 bookkeeping on the common membership row (nullable additions only).
-- Kicked users keep status 'reject' plus kicked_at, so they cannot apply again.
-- ---------------------------------------------------------------------------
alter table public.ride_memberships add column if not exists requested_at timestamptz not null default now();
alter table public.ride_memberships add column if not exists decided_at timestamptz;
alter table public.ride_memberships add column if not exists kicked_at timestamptz;

-- The host is the first participant (spec F-02 "등록 후"). F-02 should insert this row;
-- this module only fills it in when it is missing, never overwrites it.
create or replace function companion_private.ensure_host_membership(p_ride_id uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.ride_memberships(ride_id, user_id, status, decided_at)
  select r.id, r.host_id, 'approved', now() from public.rides r where r.id = p_ride_id
  on conflict (ride_id, user_id) do nothing;
$$;
insert into public.ride_memberships(ride_id, user_id, status, decided_at)
select r.id, r.host_id, 'approved', now() from public.rides r
on conflict (ride_id, user_id) do nothing;

-- Seats taken = host + approved non-host members (correct even if the host row is missing).
create or replace function companion_private.ride_occupancy(p_ride_id uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select 1 + count(*)::integer
  from public.ride_memberships m join public.rides r on r.id = m.ride_id
  where m.ride_id = p_ride_id and m.status = 'approved' and m.user_id <> r.host_id;
$$;

create or replace function companion_private.display_name(p_user_id uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select display_name from public.profiles where id = p_user_id), '알 수 없는 사용자');
$$;

-- ---------------------------------------------------------------------------
-- F-05 messages. System notices (입장·퇴장·강제퇴장·출발·도착·삭제 예고) share the table.
-- ---------------------------------------------------------------------------
create table if not exists public.ride_messages (
  id bigint generated always as identity primary key,
  ride_id uuid not null references public.rides(id) on delete cascade,
  sender_id uuid references public.profiles(id) on delete set null,
  sender_name text,
  kind text not null default 'text' check (kind in ('text', 'system')),
  body text not null check (length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  check (kind = 'system' or sender_name is not null)
);
create index if not exists ride_messages_ride_idx on public.ride_messages(ride_id, id);

create table if not exists companion_private.ride_flow_marks (
  ride_id uuid primary key references public.rides(id) on delete cascade,
  deletion_warned_at timestamptz
);

alter table public.ride_messages enable row level security;
revoke all on public.ride_messages from public, anon, authenticated;
grant select on public.ride_messages to authenticated;
grant all on public.ride_messages to service_role;
revoke all on companion_private.ride_flow_marks from public, anon, authenticated, service_role;
alter table companion_private.ride_flow_marks enable row level security; -- no policies: owner-only

-- Host and approved participants only, until 12 hours after the departure time.
create or replace function companion_private.can_chat(p_ride_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and exists (
    select 1 from public.rides r
    where r.id = p_ride_id
      and now() < r.departure_at + companion_private.flow_setting('chat_lifetime')
      and (r.host_id = auth.uid() or exists (
        select 1 from public.ride_memberships m
        where m.ride_id = r.id and m.user_id = auth.uid() and m.status = 'approved')));
$$;
revoke all on function companion_private.can_chat(uuid) from public, anon, authenticated, service_role;
grant execute on function companion_private.can_chat(uuid) to authenticated;

drop policy if exists ride_messages_members on public.ride_messages;
create policy ride_messages_members on public.ride_messages
  for select to authenticated using (companion_private.can_chat(ride_id));

create or replace function companion_private.post_system_message(p_ride_id uuid, p_body text) returns void
language sql security definer set search_path = '' as $$
  insert into public.ride_messages(ride_id, kind, body) values (p_ride_id, 'system', p_body);
$$;

-- Realtime delivery (RLS still applies to each subscriber).
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'ride_messages') then
    alter publication supabase_realtime add table public.ride_messages;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- F-06 timers for one ride. Idempotent; called by every F-06 action, by the state
-- reader and by the per-minute job, so the result never depends on cron latency.
-- ---------------------------------------------------------------------------
create or replace function companion_private.settle_ride(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ride public.rides%rowtype; v_now timestamptz := now();
  v_boarded integer; v_unresolved integer; v_names text;
begin
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found or v_ride.status not in ('recruiting', 'full') then return; end if;
  if v_ride.departed_at is null then
    if v_now < v_ride.departure_at then return; end if;
    perform companion_private.ensure_host_membership(p_ride_id);
    select count(*) filter (where boarded_at is not null and not no_show),
           count(*) filter (where boarded_at is null and not no_show)
      into v_boarded, v_unresolved
      from public.ride_memberships where ride_id = p_ride_id and status = 'approved';
    if v_boarded = 0 then
      -- Nobody used the app: close without recording no-shows (spec F-06 제안).
      if v_now >= v_ride.departure_at + companion_private.flow_setting('no_boarding_close') then
        update public.rides set status = 'completed', ended_at = v_now where id = p_ride_id;
        perform companion_private.post_system_message(p_ride_id,
          '출발 확인이 없어 팟을 종료했어요. 참여 안 함은 기록하지 않아요.');
      end if;
      return;
    end if;
    if v_unresolved > 0 and v_now >= v_ride.departure_at + companion_private.flow_setting('absence_timeout') then
      select string_agg(p.display_name, ', ' order by p.display_name) into v_names
        from public.ride_memberships m join public.profiles p on p.id = m.user_id
        where m.ride_id = p_ride_id and m.status = 'approved' and m.boarded_at is null and not m.no_show;
      update public.ride_memberships set no_show = true
        where ride_id = p_ride_id and status = 'approved' and boarded_at is null and not no_show;
      perform companion_private.post_system_message(p_ride_id,
        coalesce(v_names, '확인하지 않은 참여자') || '님은 응답이 없어 참여 안 함으로 기록됐어요.');
      v_unresolved := 0;
    end if;
    if v_unresolved = 0 then
      update public.rides set departed_at = v_now, status = 'full' where id = p_ride_id;
      perform companion_private.post_system_message(p_ride_id, '출발 확인이 끝났어요. 안전하게 이동하세요!');
      v_ride.departed_at := v_now;
    end if;
  end if;
  if v_ride.departed_at is not null and v_ride.ended_at is null
    and v_now >= v_ride.departed_at + companion_private.flow_setting('auto_arrival') then
    update public.rides set status = 'completed', ended_at = v_now where id = p_ride_id;
    perform companion_private.post_system_message(p_ride_id,
      '출발 후 3시간이 지나 운행을 자동으로 종료했어요. 함께 탄 사람을 평가해 주세요.');
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- F-04 참여 신청·승인·거절·강제퇴장·자진 퇴장·팟 취소
-- ---------------------------------------------------------------------------
create or replace function companion_private.request_join(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype; v_member public.ride_memberships%rowtype;
begin
  if v_user is null then raise insufficient_privilege; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found then raise exception 'ride_missing'; end if;
  if v_ride.host_id = v_user then raise exception 'join_host'; end if;
  select * into v_member from public.ride_memberships where ride_id = p_ride_id and user_id = v_user;
  if found and v_member.kicked_at is not null then raise exception 'join_kicked'; end if;
  if found and v_member.status in ('pending', 'approved') then return; end if; -- identical retry
  if v_ride.status <> 'recruiting' or now() >= v_ride.departure_at then raise exception 'join_closed'; end if;
  if companion_private.ride_occupancy(p_ride_id) >= v_ride.capacity then raise exception 'join_full'; end if;
  if found then -- re-apply after a rejection or after leaving is allowed; after a kick it is not
    update public.ride_memberships set status = 'pending', requested_at = now(), decided_at = null
      where ride_id = p_ride_id and user_id = v_user;
  else
    insert into public.ride_memberships(ride_id, user_id, status) values (p_ride_id, v_user, 'pending');
  end if;
end $$;

create or replace function companion_private.approve_applicant(p_ride_id uuid, p_user_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ride public.rides%rowtype;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found or v_ride.host_id <> auth.uid() then raise exception 'host_only'; end if;
  if v_ride.status = 'full' then raise exception 'join_full'; end if;
  if v_ride.status <> 'recruiting' or now() >= v_ride.departure_at then raise exception 'join_closed'; end if;
  if companion_private.ride_occupancy(p_ride_id) >= v_ride.capacity then raise exception 'join_full'; end if;
  perform companion_private.ensure_host_membership(p_ride_id);
  update public.ride_memberships set status = 'approved', decided_at = now()
    where ride_id = p_ride_id and user_id = p_user_id and status = 'pending';
  if not found then raise exception 'applicant_missing'; end if;
  perform companion_private.post_system_message(p_ride_id,
    companion_private.display_name(p_user_id) || '님이 들어왔어요.');
  if companion_private.ride_occupancy(p_ride_id) >= v_ride.capacity then
    update public.rides set status = 'full' where id = p_ride_id;
    perform companion_private.post_system_message(p_ride_id, '정원이 모두 찼어요. 모집을 마감했어요.');
  end if;
end $$;

create or replace function companion_private.reject_applicant(p_ride_id uuid, p_user_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if not exists (select 1 from public.rides where id = p_ride_id and host_id = auth.uid()) then
    raise exception 'host_only';
  end if;
  update public.ride_memberships set status = 'reject', decided_at = now()
    where ride_id = p_ride_id and user_id = p_user_id and status = 'pending';
  if not found then raise exception 'applicant_missing'; end if;
end $$;

-- Re-open recruiting when a seat frees up before the departure time (spec F-04).
create or replace function companion_private.reopen_if_seat(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ride public.rides%rowtype;
begin
  select * into v_ride from public.rides where id = p_ride_id;
  if v_ride.status = 'full' and v_ride.departed_at is null and now() < v_ride.departure_at
    and companion_private.ride_occupancy(p_ride_id) < v_ride.capacity then
    update public.rides set status = 'recruiting' where id = p_ride_id;
    perform companion_private.post_system_message(p_ride_id, '자리가 생겨 다시 모집 중이에요.');
  end if;
end $$;

-- Kicks are the host's decision, so they are not recorded as no-shows (spec F-04).
create or replace function companion_private.kick_participant(p_ride_id uuid, p_user_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ride public.rides%rowtype;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found or v_ride.host_id <> auth.uid() then raise exception 'host_only'; end if;
  if p_user_id = v_ride.host_id then raise exception 'participant_missing'; end if;
  if v_ride.departed_at is not null or v_ride.status not in ('recruiting', 'full') then
    raise exception 'kick_closed';
  end if;
  update public.ride_memberships set status = 'reject', kicked_at = now(), decided_at = now(),
      boarded_at = null, no_show = false
    where ride_id = p_ride_id and user_id = p_user_id and status = 'approved';
  if not found then raise exception 'participant_missing'; end if;
  perform companion_private.post_system_message(p_ride_id,
    companion_private.display_name(p_user_id) || '님이 방장에 의해 퇴장됐어요.');
  perform companion_private.reopen_if_seat(p_ride_id);
  perform companion_private.settle_ride(p_ride_id);
end $$;

-- Participant leaves, or an applicant withdraws a pending request. The host cancels instead.
create or replace function companion_private.leave_ride(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype; v_status text;
begin
  if v_user is null then raise insufficient_privilege; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found then raise exception 'ride_missing'; end if;
  if v_ride.host_id = v_user then raise exception 'host_cannot_leave'; end if;
  select status into v_status from public.ride_memberships where ride_id = p_ride_id and user_id = v_user;
  if v_status = 'pending' then
    delete from public.ride_memberships where ride_id = p_ride_id and user_id = v_user;
    return;
  end if;
  if v_status is distinct from 'approved' then raise exception 'not_participant'; end if;
  if v_ride.departed_at is not null or v_ride.status not in ('recruiting', 'full') then
    raise exception 'leave_closed';
  end if;
  delete from public.ride_memberships where ride_id = p_ride_id and user_id = v_user;
  perform companion_private.post_system_message(p_ride_id,
    companion_private.display_name(v_user) || '님이 나갔어요.');
  perform companion_private.reopen_if_seat(p_ride_id);
  perform companion_private.settle_ride(p_ride_id);
end $$;

create or replace function companion_private.cancel_ride(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ride public.rides%rowtype;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found or v_ride.host_id <> auth.uid() then raise exception 'host_only'; end if;
  if v_ride.departed_at is not null or v_ride.status not in ('recruiting', 'full') then
    raise exception 'cancel_closed';
  end if;
  update public.rides set status = 'cancelled' where id = p_ride_id;
  perform companion_private.post_system_message(p_ride_id, '방장이 팟을 취소했어요.');
end $$;

-- ---------------------------------------------------------------------------
-- F-05 sending. Returns the stored row so the sender sees it before realtime arrives.
-- ---------------------------------------------------------------------------
create or replace function companion_private.send_ride_message(p_ride_id uuid, p_body text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_body text := btrim(coalesce(p_body, '')); v_row public.ride_messages%rowtype;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if not companion_private.can_chat(p_ride_id) then raise exception 'chat_closed'; end if;
  if length(v_body) = 0 or length(v_body) > 1000 then raise exception 'message_invalid'; end if;
  insert into public.ride_messages(ride_id, sender_id, sender_name, kind, body)
    values (p_ride_id, auth.uid(), companion_private.display_name(auth.uid()), 'text', v_body)
    returning * into v_row;
  return to_jsonb(v_row);
end $$;

-- ---------------------------------------------------------------------------
-- F-06 탑승·불참자·도착 확인
-- ---------------------------------------------------------------------------
create or replace function companion_private.confirm_boarding(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype; v_member public.ride_memberships%rowtype;
begin
  if v_user is null then raise insufficient_privilege; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found then raise exception 'ride_missing'; end if;
  if v_ride.departed_at is not null or v_ride.status not in ('recruiting', 'full') then
    raise exception 'boarding_closed';
  end if;
  if now() < v_ride.departure_at - companion_private.flow_setting('boarding_opens_before') then
    raise exception 'boarding_not_open';
  end if;
  perform companion_private.ensure_host_membership(p_ride_id);
  select * into v_member from public.ride_memberships where ride_id = p_ride_id and user_id = v_user;
  if not found or v_member.status <> 'approved' then raise exception 'not_participant'; end if;
  if v_member.no_show then raise exception 'marked_absent'; end if;
  if v_member.boarded_at is null then
    update public.ride_memberships set boarded_at = now() where ride_id = p_ride_id and user_id = v_user;
    perform companion_private.post_system_message(p_ride_id,
      companion_private.display_name(v_user) || '님이 탑승을 확인했어요.');
  end if;
  perform companion_private.settle_ride(p_ride_id);
end $$;

-- A boarded participant answers "왔어요 / 안 왔어요" for someone who has not confirmed.
create or replace function companion_private.answer_absence(p_ride_id uuid, p_user_id uuid, p_present boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype;
begin
  if v_user is null then raise insufficient_privilege; end if;
  if p_present is null or p_user_id is null or p_user_id = v_user then raise exception 'absence_invalid'; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found then raise exception 'ride_missing'; end if;
  if v_ride.departed_at is not null or v_ride.status not in ('recruiting', 'full') then
    raise exception 'boarding_closed';
  end if;
  if now() < v_ride.departure_at then raise exception 'boarding_not_open'; end if;
  if not exists (select 1 from public.ride_memberships where ride_id = p_ride_id and user_id = v_user
    and status = 'approved' and boarded_at is not null and not no_show) then
    raise exception 'answer_ineligible';
  end if;
  if p_present then
    update public.ride_memberships set boarded_at = now()
      where ride_id = p_ride_id and user_id = p_user_id and status = 'approved'
        and boarded_at is null and not no_show;
  else
    update public.ride_memberships set no_show = true
      where ride_id = p_ride_id and user_id = p_user_id and status = 'approved'
        and boarded_at is null and not no_show;
  end if;
  if not found then raise exception 'absence_resolved'; end if;
  perform companion_private.post_system_message(p_ride_id,
    case when p_present
      then companion_private.display_name(v_user) || '님이 ' || companion_private.display_name(p_user_id) || '님의 탑승을 확인했어요.'
      else companion_private.display_name(p_user_id) || '님이 참여 안 함으로 기록됐어요.'
    end);
  perform companion_private.settle_ride(p_ride_id);
end $$;

create or replace function companion_private.confirm_arrival(p_ride_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype;
begin
  if v_user is null then raise insufficient_privilege; end if;
  perform companion_private.settle_ride(p_ride_id);
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found then raise exception 'ride_missing'; end if;
  if v_ride.status = 'completed' and v_ride.departed_at is not null then return; end if; -- already arrived
  if v_ride.departed_at is null or v_ride.status not in ('recruiting', 'full') then
    raise exception 'arrival_closed';
  end if;
  if not exists (select 1 from public.ride_memberships where ride_id = p_ride_id and user_id = v_user
    and status = 'approved' and boarded_at is not null and not no_show) then
    raise exception 'answer_ineligible';
  end if;
  update public.rides set status = 'completed', ended_at = now() where id = p_ride_id;
  perform companion_private.post_system_message(p_ride_id,
    companion_private.display_name(v_user) || '님이 도착을 확인했어요. 운행이 끝났어요. 함께 탄 사람을 평가해 주세요.');
  perform companion_private.post_system_message(p_ride_id,
    greatest(1, ceil(extract(epoch from v_ride.departure_at
      + companion_private.flow_setting('chat_lifetime') - now()) / 3600))::integer
    || '시간 후 채팅방이 삭제돼요. 요금 분담은 미리 끝내 주세요.');
end $$;

-- ---------------------------------------------------------------------------
-- State for the chat screen: phase, members' boarding states, deadlines.
-- Host and approved participants only (also after the chat itself expired).
-- ---------------------------------------------------------------------------
create or replace function companion_private.ride_flow_state(p_ride_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype; v_now timestamptz;
begin
  if v_user is null then raise insufficient_privilege; end if;
  if not exists (select 1 from public.rides r where r.id = p_ride_id and (r.host_id = v_user
    or exists (select 1 from public.ride_memberships m where m.ride_id = r.id and m.user_id = v_user
      and m.status = 'approved'))) then
    raise insufficient_privilege;
  end if;
  perform companion_private.settle_ride(p_ride_id);
  perform companion_private.ensure_host_membership(p_ride_id);
  select * into v_ride from public.rides where id = p_ride_id;
  v_now := now();
  return jsonb_build_object(
    'ride_id', v_ride.id,
    'host_id', v_ride.host_id,
    'status', v_ride.status,
    'capacity', v_ride.capacity,
    'occupancy', companion_private.ride_occupancy(p_ride_id),
    'departure_at', v_ride.departure_at,
    'departed_at', v_ride.departed_at,
    'ended_at', v_ride.ended_at,
    'server_now', v_now,
    'phase', case
      when v_ride.status = 'cancelled' then 'cancelled'
      when v_ride.status = 'completed' then 'ended'
      when v_ride.departed_at is not null then 'departed'
      when v_now >= v_ride.departure_at - companion_private.flow_setting('boarding_opens_before') then 'boarding'
      else 'before' end,
    'absence_deadline', v_ride.departure_at + companion_private.flow_setting('absence_timeout'),
    'auto_end_at', v_ride.departed_at + companion_private.flow_setting('auto_arrival'),
    'chat_expires_at', v_ride.departure_at + companion_private.flow_setting('chat_lifetime'),
    'pending_count', case when v_ride.host_id = v_user then (select count(*) from public.ride_memberships
      where ride_id = p_ride_id and status = 'pending') else 0 end,
    'members', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id, 'display_name', p.display_name, 'is_host', p.id = v_ride.host_id,
        'boarded_at', m.boarded_at, 'no_show', m.no_show)
        order by (p.id <> v_ride.host_id), m.decided_at nulls first, p.display_name), '[]'::jsonb)
      from public.ride_memberships m join public.profiles p on p.id = m.user_id
      where m.ride_id = p_ride_id and m.status = 'approved'));
end $$;

-- Per-minute job: timers, the one-hour deletion warning, and chat deletion (spec F-05/F-06).
create or replace function public.process_ride_flow_timers() returns void
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  for v_id in select id from public.rides
    where status in ('recruiting', 'full') and departure_at <= now()
      and departure_at > now() - interval '2 days'
  loop
    perform companion_private.settle_ride(v_id);
  end loop;
  with due as (
    select r.id from public.rides r
    where now() >= r.departure_at + companion_private.flow_setting('chat_lifetime')
                     - companion_private.flow_setting('deletion_warning')
      and now() < r.departure_at + companion_private.flow_setting('chat_lifetime')
      and exists (select 1 from public.ride_messages m where m.ride_id = r.id)
      and not exists (select 1 from companion_private.ride_flow_marks f
        where f.ride_id = r.id and f.deletion_warned_at is not null)
  ), marked as (
    insert into companion_private.ride_flow_marks(ride_id, deletion_warned_at)
    select id, now() from due
    on conflict (ride_id) do update set deletion_warned_at = excluded.deletion_warned_at
    returning ride_id
  )
  insert into public.ride_messages(ride_id, kind, body)
  select ride_id, 'system', '1시간 후 채팅방이 삭제돼요. 요금 분담은 미리 끝내 주세요.' from marked;
  delete from public.ride_messages m using public.rides r
    where m.ride_id = r.id and now() >= r.departure_at + companion_private.flow_setting('chat_lifetime');
end $$;

-- ---------------------------------------------------------------------------
-- Public RPCs retain caller identity; guarded implementations are not exposed.
-- ---------------------------------------------------------------------------
create or replace function public.request_join(p_ride_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.request_join(p_ride_id); $$;
create or replace function public.approve_applicant(p_ride_id uuid, p_user_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.approve_applicant(p_ride_id, p_user_id); $$;
create or replace function public.reject_applicant(p_ride_id uuid, p_user_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.reject_applicant(p_ride_id, p_user_id); $$;
create or replace function public.kick_participant(p_ride_id uuid, p_user_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.kick_participant(p_ride_id, p_user_id); $$;
create or replace function public.leave_ride(p_ride_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.leave_ride(p_ride_id); $$;
create or replace function public.cancel_ride(p_ride_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.cancel_ride(p_ride_id); $$;
create or replace function public.send_ride_message(p_ride_id uuid, p_body text) returns jsonb
language sql security invoker set search_path = '' as $$ select companion_private.send_ride_message(p_ride_id, p_body); $$;
create or replace function public.confirm_boarding(p_ride_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.confirm_boarding(p_ride_id); $$;
create or replace function public.answer_absence(p_ride_id uuid, p_user_id uuid, p_present boolean) returns void
language sql security invoker set search_path = '' as $$ select companion_private.answer_absence(p_ride_id, p_user_id, p_present); $$;
create or replace function public.confirm_arrival(p_ride_id uuid) returns void
language sql security invoker set search_path = '' as $$ select companion_private.confirm_arrival(p_ride_id); $$;
create or replace function public.get_ride_flow_state(p_ride_id uuid) returns jsonb
language sql security invoker set search_path = '' as $$ select companion_private.ride_flow_state(p_ride_id); $$;
-- Marker read by the app: missing function = this migration is not applied.
create or replace function public.ride_flow_module_version() returns integer
language sql stable security invoker set search_path = '' as $$ select 1; $$;

-- Internal helpers: owner only.
revoke all on function companion_private.ensure_host_membership(uuid), companion_private.ride_occupancy(uuid),
  companion_private.display_name(uuid), companion_private.post_system_message(uuid, text),
  companion_private.settle_ride(uuid), companion_private.reopen_if_seat(uuid)
  from public, anon, authenticated, service_role;
-- Guarded implementations: callable only through the public wrappers by signed-in users.
revoke all on function companion_private.request_join(uuid), companion_private.approve_applicant(uuid, uuid),
  companion_private.reject_applicant(uuid, uuid), companion_private.kick_participant(uuid, uuid),
  companion_private.leave_ride(uuid), companion_private.cancel_ride(uuid),
  companion_private.send_ride_message(uuid, text), companion_private.confirm_boarding(uuid),
  companion_private.answer_absence(uuid, uuid, boolean), companion_private.confirm_arrival(uuid),
  companion_private.ride_flow_state(uuid)
  from public, anon, authenticated, service_role;
grant execute on function companion_private.request_join(uuid), companion_private.approve_applicant(uuid, uuid),
  companion_private.reject_applicant(uuid, uuid), companion_private.kick_participant(uuid, uuid),
  companion_private.leave_ride(uuid), companion_private.cancel_ride(uuid),
  companion_private.send_ride_message(uuid, text), companion_private.confirm_boarding(uuid),
  companion_private.answer_absence(uuid, uuid, boolean), companion_private.confirm_arrival(uuid),
  companion_private.ride_flow_state(uuid)
  to authenticated;
-- Remove PostgreSQL's default PUBLIC execute grant on every entry point.
revoke all on function public.request_join(uuid), public.approve_applicant(uuid, uuid),
  public.reject_applicant(uuid, uuid), public.kick_participant(uuid, uuid), public.leave_ride(uuid),
  public.cancel_ride(uuid), public.send_ride_message(uuid, text), public.confirm_boarding(uuid),
  public.answer_absence(uuid, uuid, boolean), public.confirm_arrival(uuid), public.get_ride_flow_state(uuid),
  public.ride_flow_module_version(), public.process_ride_flow_timers()
  from public, anon, authenticated;
grant execute on function public.request_join(uuid), public.approve_applicant(uuid, uuid),
  public.reject_applicant(uuid, uuid), public.kick_participant(uuid, uuid), public.leave_ride(uuid),
  public.cancel_ride(uuid), public.send_ride_message(uuid, text), public.confirm_boarding(uuid),
  public.answer_absence(uuid, uuid, boolean), public.confirm_arrival(uuid), public.get_ride_flow_state(uuid),
  public.ride_flow_module_version()
  to authenticated;
grant execute on function public.process_ride_flow_timers() to service_role;

-- Per-minute timers (pg_cron). Relative times only, so the cron time zone does not matter.
create extension if not exists pg_cron;
select cron.schedule('gachita-ride-flow-timers', '* * * * *', 'select public.process_ride_flow_timers();');
commit;

-- ===== 202610210000_keepalive.sql =====
-- 무료 요금제 자동 일시정지(7일 무요청) 방지용.
-- .github/workflows/supabase-keepalive.yml 이 3일마다 이 함수를 호출한다.
-- 데이터를 읽거나 쓰지 않고 현재 시각만 돌려준다.
begin;
create or replace function public.keepalive() returns timestamptz
language sql stable security invoker set search_path = '' as $$
  select now();
$$;
revoke all on function public.keepalive() from public;
grant execute on function public.keepalive() to anon, authenticated;
commit;

-- ===== 202610210001_f02_create_ride.sql =====
-- F-02 동행팟 등록 (회의록 2026-09-21 F-02).
-- 앱의 "팟 올리기" → create_ride RPC 한 번으로 팟 생성 + 방장을 첫 참여자로 등록.
-- 규칙은 앱에서도 검사하지만, 최종 판단은 여기서 한다.
--   · 카테고리: 택시만 (카풀은 후순위)
--   · 출발지 ≠ 도착지, 각 40자 이하
--   · 출발 날짜: 오늘부터 7일 후까지 (한국 시각 기준), 지금보다 이후
--   · 출발 시각: 15분 단위 (00, 15, 30, 45분)
--   · 모집 인원: 본인 포함 2~4명
--   · 조건: 100자 이하
-- F-08 키워드 알림은 rides insert 트리거가 자동으로 처리한다.
begin;
create schema if not exists companion_private;
revoke all on schema companion_private from public, anon, authenticated;
grant usage on schema companion_private to authenticated;

do $$ begin
  perform id, host_id, origin_name, destination_name, condition_text, capacity,
    departure_at, status from public.rides limit 0;
  perform ride_id, user_id, status from public.ride_memberships limit 0;
end $$;

create or replace function companion_private.create_ride(
  p_category text,
  p_origin text,
  p_destination text,
  p_departure_at timestamptz,
  p_capacity integer,
  p_condition text
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_origin text := btrim(coalesce(p_origin, ''));
  v_destination text := btrim(coalesce(p_destination, ''));
  v_condition text := btrim(coalesce(p_condition, ''));
  v_local timestamp := p_departure_at at time zone 'Asia/Seoul';
  v_today date := (now() at time zone 'Asia/Seoul')::date;
  v_id uuid;
begin
  if v_user is null then raise insufficient_privilege; end if;
  if not exists (select 1 from public.profiles where id = v_user) then
    raise exception 'ride_profile_missing';
  end if;
  if coalesce(p_category, '') <> 'taxi' then raise exception 'ride_category_unavailable'; end if;
  if v_origin = '' or v_destination = '' then raise exception 'ride_place_required'; end if;
  if char_length(v_origin) > 40 or char_length(v_destination) > 40 then raise exception 'ride_place_too_long'; end if;
  if lower(v_origin) = lower(v_destination) then raise exception 'ride_same_place'; end if;
  if p_departure_at is null or p_departure_at <= now() then raise exception 'ride_time_past'; end if;
  if v_local::date > v_today + 7 then raise exception 'ride_date_range'; end if;
  if extract(minute from v_local)::integer % 15 <> 0 or extract(second from v_local) <> 0 then
    raise exception 'ride_time_step';
  end if;
  if p_capacity is null or p_capacity not between 2 and 4 then raise exception 'ride_capacity'; end if;
  if char_length(v_condition) > 100 then raise exception 'ride_condition_too_long'; end if;
  -- 도배 방지: 동시에 모집 중인 내 팟은 3개까지
  if (select count(*) from public.rides
      where host_id = v_user and status in ('recruiting', 'full') and departure_at > now()) >= 3 then
    raise exception 'ride_host_limit';
  end if;

  insert into public.rides(host_id, origin_name, destination_name, condition_text, capacity, departure_at, status)
  values (v_user, v_origin, v_destination, v_condition, p_capacity, p_departure_at, 'recruiting')
  returning id into v_id;

  -- 방장은 첫 번째 참여자 (F-04 의 ensure_host_membership 과 같은 형태)
  insert into public.ride_memberships(ride_id, user_id, status)
  values (v_id, v_user, 'approved')
  on conflict (ride_id, user_id) do nothing;

  return v_id;
end $$;

create or replace function public.create_ride(
  p_category text,
  p_origin text,
  p_destination text,
  p_departure_at timestamptz,
  p_capacity integer,
  p_condition text
) returns uuid
language sql security invoker set search_path = '' as $$
  select companion_private.create_ride(p_category, p_origin, p_destination, p_departure_at, p_capacity, p_condition);
$$;

revoke all on function companion_private.create_ride(text, text, text, timestamptz, integer, text),
  public.create_ride(text, text, text, timestamptz, integer, text)
  from public, anon, authenticated, service_role;
grant execute on function companion_private.create_ride(text, text, text, timestamptz, integer, text),
  public.create_ride(text, text, text, timestamptz, integer, text) to authenticated;
commit;

