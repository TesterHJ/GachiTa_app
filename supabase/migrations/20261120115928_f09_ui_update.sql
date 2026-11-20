begin;

-- Inbox visibility is separate from notification delivery and read receipts.
create table public.notification_inbox_state (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  cleared_through timestamptz,
  dismissed_keys text[] not null default '{}'
);
alter table public.notification_inbox_state enable row level security;
revoke all on public.notification_inbox_state from public, anon, authenticated;
grant select, insert, update on public.notification_inbox_state to authenticated;
grant all on public.notification_inbox_state to service_role;
create policy inbox_state_read_self on public.notification_inbox_state
  for select to authenticated using (user_id = (select auth.uid()));
create policy inbox_state_insert_self on public.notification_inbox_state
  for insert to authenticated with check (user_id = (select auth.uid()));
create policy inbox_state_update_self on public.notification_inbox_state
  for update to authenticated using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

create function public.get_notification_inbox_state() returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return coalesce((
    select jsonb_build_object('cleared_through', cleared_through, 'dismissed_keys', dismissed_keys)
    from public.notification_inbox_state where user_id = auth.uid()
  ), '{"cleared_through":null,"dismissed_keys":[]}'::jsonb);
end $$;

create function public.dismiss_notification(
  p_notice_id uuid, p_source text, p_rating_ride_id uuid default null
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare v_keys text[];
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_notice_id is null or p_source is null or p_source not in ('ride','keyword','rating') then
    raise exception 'notification_source_invalid' using errcode = '22023';
  end if;
  v_keys := array[p_source || ':' || p_notice_id::text];
  if p_rating_ride_id is not null then
    v_keys := array_append(v_keys, 'rating:' || p_rating_ride_id::text);
  end if;
  insert into public.notification_inbox_state as current_state(user_id, dismissed_keys)
    values (auth.uid(), v_keys)
    on conflict (user_id) do update set dismissed_keys = (
      select array_agg(distinct item) from unnest(current_state.dismissed_keys || excluded.dismissed_keys) as keys(item)
    );
  return public.get_notification_inbox_state();
end $$;

-- The UI supplies the newest displayed timestamp. Replays keep the same cutoff,
-- and notices arriving while the confirmation dialog is open remain visible.
create function public.clear_notifications(p_through timestamptz) returns jsonb
language plpgsql security invoker set search_path = '' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_through is null or not isfinite(p_through) then
    raise exception 'notification_cutoff_invalid' using errcode = '22023';
  end if;
  insert into public.notification_inbox_state as current_state(user_id, cleared_through)
    values (auth.uid(), p_through)
    on conflict (user_id) do update set
      cleared_through = greatest(current_state.cleared_through, excluded.cleared_through);
  return public.get_notification_inbox_state();
end $$;

-- Filter before LIMIT so dismissing a page reveals older visible notices.
-- get_notification is unchanged: push/deep links can still resolve their target.
create or replace function public.list_notifications() returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare v_cleared timestamptz; v_keys text[];
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  select cleared_through, dismissed_keys into v_cleared, v_keys
    from public.notification_inbox_state where user_id = auth.uid();
  v_keys := coalesce(v_keys, '{}');
  return (
    select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc, x.source, x.id), '[]'::jsonb)
    from (
      select * from (
        select id, ride_id, title, body, created_at, read_at, event_type, target, expires_at, 'ride'::text as source
          from public.ride_notifications where user_id = auth.uid()
        union all
        select id, ride_id, title, body, created_at, read_at, 'keyword_match', 'detail', null, 'keyword'
          from public.keyword_notifications where user_id = auth.uid()
      ) inbox
      where (v_cleared is null or created_at > v_cleared)
        and not ((source || ':' || id::text) = any(v_keys))
      order by created_at desc, source, id limit 100
    ) x
  );
end $$;

revoke all on function public.get_notification_inbox_state(), public.dismiss_notification(uuid,text,uuid),
  public.clear_notifications(timestamptz), public.list_notifications() from public, anon, authenticated, service_role;
grant execute on function public.get_notification_inbox_state(), public.dismiss_notification(uuid,text,uuid),
  public.clear_notifications(timestamptz), public.list_notifications() to authenticated;

commit;
