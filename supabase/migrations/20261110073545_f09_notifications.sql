-- F-09. Additive only: does not restore or broaden the team's existing policies.
begin;
alter table public.notification_preferences add column if not exists chat_enabled boolean not null default true;
alter table public.notification_preferences add column if not exists ride_enabled boolean not null default true;

create table public.ride_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  ride_id uuid not null references public.rides(id) on delete cascade,
  event_key text not null,
  subject_id uuid references public.profiles(id) on delete set null,
  event_type text not null check (event_type in ('join_requested','join_approved','join_rejected','member_kicked','member_left','ride_cancelled','chat_message','boarding_requested','member_boarded','absence_check','member_absent','ride_departed','ride_ended','ride_closed','chat_expiring')),
  target text not null check (target in ('detail','applicants','chat','rating','inbox')),
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  read_at timestamptz,
  expires_at timestamptz,
  unique(user_id,event_key)
);
create index ride_notifications_inbox_idx on public.ride_notifications(user_id,created_at desc,id);
create index ride_notifications_ride_idx on public.ride_notifications(ride_id);
create table public.ride_push_jobs (
  notification_id uuid primary key references public.ride_notifications(id) on delete cascade,
  status text not null default 'pending' check(status in ('pending','processing','sent','skipped','failed')),
  attempts integer not null default 0,
  available_at timestamptz not null default now(),
  locked_at timestamptz,
  lease_id uuid,
  last_error text
);
create index ride_push_jobs_due_idx on public.ride_push_jobs(available_at) where status in ('pending','processing');
create table public.ride_push_deliveries (
  notification_id uuid not null references public.ride_notifications(id) on delete cascade,
  token text not null,
  status text not null default 'pending' check(status in ('pending','sent','skipped')),
  primary key(notification_id,token)
);
alter table public.ride_notifications enable row level security;
alter table public.ride_push_jobs enable row level security;
alter table public.ride_push_deliveries enable row level security;
revoke all on public.ride_notifications,public.ride_push_jobs,public.ride_push_deliveries from public,anon,authenticated;
grant select on public.ride_notifications to authenticated;
grant all on public.ride_notifications,public.ride_push_jobs,public.ride_push_deliveries to service_role;
create policy ride_notices_mine on public.ride_notifications for select to authenticated using(user_id=(select auth.uid()));

-- Called only by triggers/timers; never accept a client-supplied recipient.
create function companion_private.emit_ride_notice(p_user uuid,p_ride uuid,p_key text,p_type text,p_target text,p_title text,p_body text,p_expires timestamptz default null,p_subject uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
  insert into public.ride_notifications(user_id,ride_id,event_key,event_type,target,title,body,expires_at,subject_id)
    values(p_user,p_ride,p_key,p_type,p_target,p_title,p_body,p_expires,p_subject)
    on conflict(user_id,event_key) do nothing returning id into v_id;
  if v_id is not null then insert into public.ride_push_jobs(notification_id) values(v_id); end if;
end $$;
create function companion_private.emit_ride_group(p_ride uuid,p_key text,p_type text,p_target text,p_title text,p_body text,p_actor uuid default null,p_boarded_only boolean default false,p_pending boolean default false,p_expires timestamptz default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_user uuid;
begin
  for v_user in select m.user_id from public.ride_memberships m where m.ride_id=p_ride
    and (m.status='approved' or (p_pending and m.status='pending'))
    and (p_actor is null or m.user_id<>p_actor)
    and (not p_boarded_only or (m.boarded_at is not null and not m.no_show))
  loop perform companion_private.emit_ride_notice(v_user,p_ride,p_key,p_type,p_target,p_title,p_body,p_expires); end loop;
end $$;

create function companion_private.notify_membership_change() returns trigger language plpgsql security definer set search_path='' as $$
declare v_ride public.rides%rowtype; v_user uuid; v_name text; v_key text := gen_random_uuid()::text;
begin
  v_user := case when tg_op='DELETE' then old.user_id else new.user_id end;
  select * into v_ride from public.rides where id=case when tg_op='DELETE' then old.ride_id else new.ride_id end;
  if not found then return null; end if;
  select display_name into v_name from public.profiles where id=v_user;
  v_name := coalesce(v_name,'동승자');
  if tg_op='DELETE' then
    if old.status='approved' then
      perform companion_private.emit_ride_group(v_ride.id,v_key,'member_left','chat','참여자가 팟에서 나갔어요',v_name||'님이 팟에서 나갔어요.',v_user,false,false,v_ride.departure_at+companion_private.flow_setting('chat_lifetime'));
    end if;
    return null;
  end if;
  if new.status='pending' and (tg_op='INSERT' or old.status<>'pending') then
    perform companion_private.emit_ride_notice(v_ride.host_id,v_ride.id,v_key,'join_requested','applicants','새로운 참여 신청',v_name||'님이 '||v_ride.origin_name||' → '||v_ride.destination_name||' 팟에 참여를 신청했어요.',v_ride.departure_at,v_user);
  elsif tg_op='UPDATE' and old.status='pending' and new.status='approved' then
    perform companion_private.emit_ride_notice(v_user,v_ride.id,v_key,'join_approved','chat','참여 신청이 승인됐어요','채팅방에서 동승자와 인사해 보세요.',v_ride.departure_at+companion_private.flow_setting('chat_lifetime'));
  elsif tg_op='UPDATE' and new.kicked_at is not null and old.kicked_at is null then
    perform companion_private.emit_ride_notice(v_user,v_ride.id,v_key,'member_kicked','inbox','팟 참여가 종료됐어요','방장이 회원님을 내보냈어요. 해당 팟에는 다시 신청할 수 없어요.');
  elsif tg_op='UPDATE' and old.status='pending' and new.status='reject' then
    perform companion_private.emit_ride_notice(v_user,v_ride.id,v_key,'join_rejected','inbox','참여 신청이 거절됐어요',v_ride.origin_name||' → '||v_ride.destination_name||' 팟의 참여 신청이 거절됐어요.');
  end if;
  if tg_op='UPDATE' and new.status='approved' then
    if old.boarded_at is null and new.boarded_at is not null and not new.no_show then
      perform companion_private.emit_ride_group(v_ride.id,v_key||':boarded','member_boarded','chat','탑승 확인',v_name||'님이 탑승을 확인했어요.',v_user,false,false,v_ride.departure_at+companion_private.flow_setting('absence_timeout'));
    end if;
    if not old.no_show and new.no_show then
      perform companion_private.emit_ride_notice(v_user,v_ride.id,v_key||':absent','member_absent','inbox','참여 안 함 기록',v_ride.origin_name||' → '||v_ride.destination_name||' 팟에서 참여 안 함으로 기록됐어요.');
    end if;
  end if;
  return null;
end $$;
create trigger f09_membership_events after insert or update or delete on public.ride_memberships for each row execute function companion_private.notify_membership_change();

create function companion_private.notify_ride_change() returns trigger language plpgsql security definer set search_path='' as $$
declare v_key text:=gen_random_uuid()::text;
begin
  if old.status is distinct from new.status and new.status='cancelled' then
    perform companion_private.emit_ride_group(new.id,v_key,'ride_cancelled','inbox','팟이 취소됐어요','방장이 '||new.origin_name||' → '||new.destination_name||' 팟을 취소했어요.',auth.uid(),false,true);
  elsif old.status is distinct from new.status and new.status='completed' then
    if new.departed_at is not null then
      perform companion_private.emit_ride_group(new.id,v_key,'ride_ended','rating','함께 탄 사람을 평가해 주세요','운행이 종료됐어요. 함께 탄 사람을 평가해 주세요.',null,true,false,new.ended_at+interval '3 days');
    else
      perform companion_private.emit_ride_group(new.id,v_key,'ride_closed','detail','팟이 종료됐어요','출발 확인이 없어 팟이 종료됐어요. 참여 안 함은 기록되지 않아요.');
    end if;
  elsif old.departed_at is null and new.departed_at is not null then
    perform companion_private.emit_ride_group(new.id,v_key,'ride_departed','chat','출발 확인 완료','출발 확인이 끝났어요. 안전하게 이동하세요!',null,true,false,new.departure_at+companion_private.flow_setting('chat_lifetime'));
  end if;
  return null;
end $$;
create trigger f09_ride_events after update on public.rides for each row execute function companion_private.notify_ride_change();
create function companion_private.notify_chat_message() returns trigger language plpgsql security definer set search_path='' as $$
declare v_expires timestamptz;
begin
  if new.kind<>'text' then return null; end if;
  select departure_at+companion_private.flow_setting('chat_lifetime') into v_expires from public.rides where id=new.ride_id;
  perform companion_private.emit_ride_group(new.ride_id,'message:'||new.id,'chat_message','chat','새로운 채팅 메시지',coalesce(new.sender_name,'동승자')||'님이 새 메시지를 보냈어요.',new.sender_id,false,false,v_expires);
  return null;
end $$;
create trigger f09_chat_events after insert on public.ride_messages for each row execute function companion_private.notify_chat_message();

create function public.process_ride_notification_timers() returns void language plpgsql security definer set search_path='' as $$
declare r record; m record; b record;
begin
  for r in select * from public.rides where status in ('recruiting','full') and departed_at is null
      and now()>=departure_at and now()<departure_at+companion_private.flow_setting('absence_timeout')
  loop
    for m in select * from public.ride_memberships where ride_id=r.id and status='approved' and not no_show loop
      if m.boarded_at is null then
        perform companion_private.emit_ride_notice(m.user_id,r.id,'boarding:'||r.id,'boarding_requested','chat','출발 시간이에요','채팅방에서 탑승했어요를 눌러 주세요.',r.departure_at+companion_private.flow_setting('absence_timeout'));
      else
        for b in select p.display_name,x.user_id from public.ride_memberships x join public.profiles p on p.id=x.user_id
          where x.ride_id=r.id and x.status='approved' and x.boarded_at is null and not x.no_show
        loop
          perform companion_private.emit_ride_notice(m.user_id,r.id,'absence:'||r.id||':'||b.user_id,'absence_check','chat','동승자의 탑승을 확인해 주세요',b.display_name||'님이 아직 탑승을 확인하지 않았어요. 함께 탑승했는지 확인해 주세요.',r.departure_at+companion_private.flow_setting('absence_timeout'),b.user_id);
        end loop;
      end if;
    end loop;
  end loop;
  for r in select * from public.rides where now()>=departure_at+companion_private.flow_setting('chat_lifetime')-companion_private.flow_setting('deletion_warning') and now()<departure_at+companion_private.flow_setting('chat_lifetime')
      and exists(select 1 from public.ride_messages chat_row where chat_row.ride_id=rides.id)
  loop
    perform companion_private.emit_ride_group(r.id,'expiry:'||r.id,'chat_expiring','chat','채팅방 삭제 예고','1시간 이내에 채팅방이 삭제돼요. 요금 분담은 미리 끝내 주세요.',null,false,false,r.departure_at+companion_private.flow_setting('chat_lifetime'));
  end loop;
end $$;

-- Explicit ownership checks also protect RPC calls from permissive legacy policies.
create function companion_private.notification_inbox(p_id uuid default null,p_source text default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) from (
    select id,ride_id,title,body,created_at,read_at,event_type,target,expires_at,'ride'::text as source
      from public.ride_notifications where user_id=auth.uid() and (p_id is null or (id=p_id and p_source='ride'))
    union all
    select id,ride_id,title,body,created_at,read_at,'keyword_match','detail',null,'keyword'
      from public.keyword_notifications where user_id=auth.uid() and (p_id is null or (id=p_id and p_source='keyword'))
    order by created_at desc,id limit 100
  ) x);
end $$;
create function public.list_notifications() returns jsonb language sql stable security invoker set search_path='' as $$ select companion_private.notification_inbox(); $$;
create function public.get_notification(p_notice_id uuid,p_source text) returns jsonb language sql stable security invoker set search_path='' as $$ select companion_private.notification_inbox(p_notice_id,p_source)->0; $$;
create function companion_private.mark_notification_read(p_notice_id uuid,p_source text) returns void
language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_source='ride' then update public.ride_notifications set read_at=coalesce(read_at,now()) where id=p_notice_id and user_id=auth.uid();
  elsif p_source='keyword' then update public.keyword_notifications set read_at=coalesce(read_at,now()) where id=p_notice_id and user_id=auth.uid();
  else raise exception 'notification_source_invalid'; end if;
  if not found then raise insufficient_privilege; end if;
end $$;
create function public.mark_notification_read(p_notice_id uuid,p_source text) returns void language sql security invoker set search_path='' as $$ select companion_private.mark_notification_read(p_notice_id,p_source); $$;
create function companion_private.get_notification_preferences() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return coalesce((select jsonb_build_object('chat_enabled',chat_enabled,'ride_enabled',ride_enabled) from public.notification_preferences where user_id=auth.uid()),'{"chat_enabled":true,"ride_enabled":true}'::jsonb);
end $$;
create function public.get_notification_preferences() returns jsonb language sql stable security invoker set search_path='' as $$ select companion_private.get_notification_preferences(); $$;
create function companion_private.set_notification_preferences(p_chat_enabled boolean,p_ride_enabled boolean) returns void language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  if p_chat_enabled is null or p_ride_enabled is null then raise exception 'notification_preferences_invalid'; end if;
  insert into public.notification_preferences(user_id,chat_enabled,ride_enabled) values(auth.uid(),p_chat_enabled,p_ride_enabled)
    on conflict(user_id) do update set chat_enabled=excluded.chat_enabled,ride_enabled=excluded.ride_enabled;
end $$;
create function public.set_notification_preferences(p_chat_enabled boolean,p_ride_enabled boolean) returns void language sql security invoker set search_path='' as $$ select companion_private.set_notification_preferences(p_chat_enabled,p_ride_enabled); $$;
create function public.notification_module_version() returns integer language sql stable security invoker set search_path='' as $$ select 1; $$;

-- Only the trusted worker may claim jobs or inspect send eligibility.
create function public.claim_ride_push_jobs(p_limit integer default 5) returns setof public.ride_push_jobs language sql security definer set search_path='' as $$
  with exhausted as (
    update public.ride_push_jobs set status='failed',lease_id=null,locked_at=null,last_error='Retry limit reached'
    where attempts>=5 and (status='pending' or status='processing' and locked_at<clock_timestamp()-interval '5 minutes')
    returning notification_id
  ), candidates as (
    select notification_id from public.ride_push_jobs where attempts<5 and ((status='pending' and available_at<=clock_timestamp()) or (status='processing' and locked_at<clock_timestamp()-interval '5 minutes'))
    order by available_at limit greatest(1,least(coalesce(p_limit,5),50)) for update skip locked
  ) update public.ride_push_jobs j set status='processing',attempts=j.attempts+1,lease_id=gen_random_uuid(),locked_at=clock_timestamp()
    from candidates c where j.notification_id=c.notification_id returning j.*;
$$;
create function public.ride_push_allowed(p_notification_id uuid) returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.ride_notifications n join public.rides r on r.id=n.ride_id
    left join public.notification_preferences p on p.user_id=n.user_id
    where n.id=p_notification_id and (n.expires_at is null or n.expires_at>now())
    and case when n.event_type='chat_message' then coalesce(p.chat_enabled,true) else coalesce(p.ride_enabled,true) end
    and (n.target<>'chat' or exists(select 1 from public.ride_memberships m where m.ride_id=n.ride_id and m.user_id=n.user_id and m.status='approved') and now()<r.departure_at+companion_private.flow_setting('chat_lifetime'))
    and (n.event_type<>'boarding_requested' or r.departed_at is null and exists(select 1 from public.ride_memberships m where m.ride_id=n.ride_id and m.user_id=n.user_id and m.boarded_at is null and not m.no_show))
    and (n.event_type<>'join_requested' or r.host_id=n.user_id and r.status in ('recruiting','full') and now()<r.departure_at
      and exists(select 1 from public.ride_memberships m where m.ride_id=n.ride_id and m.user_id=n.subject_id and m.status='pending'))
    and (n.event_type<>'absence_check' or r.departed_at is null and exists(select 1 from public.ride_memberships m where m.ride_id=n.ride_id and m.user_id=n.subject_id and m.boarded_at is null and not m.no_show)));
$$;

revoke all on function companion_private.emit_ride_notice(uuid,uuid,text,text,text,text,text,timestamptz,uuid),companion_private.emit_ride_group(uuid,text,text,text,text,text,uuid,boolean,boolean,timestamptz),companion_private.notify_membership_change(),companion_private.notify_ride_change(),companion_private.notify_chat_message() from public,anon,authenticated,service_role;
revoke all on function companion_private.notification_inbox(uuid,text),companion_private.mark_notification_read(uuid,text),companion_private.get_notification_preferences(),companion_private.set_notification_preferences(boolean,boolean),public.list_notifications(),public.get_notification(uuid,text),public.mark_notification_read(uuid,text),public.get_notification_preferences(),public.set_notification_preferences(boolean,boolean),public.notification_module_version() from public,anon,authenticated,service_role;
grant execute on function companion_private.notification_inbox(uuid,text),companion_private.mark_notification_read(uuid,text),companion_private.get_notification_preferences(),companion_private.set_notification_preferences(boolean,boolean),public.list_notifications(),public.get_notification(uuid,text),public.mark_notification_read(uuid,text),public.get_notification_preferences(),public.set_notification_preferences(boolean,boolean),public.notification_module_version() to authenticated;
revoke all on function public.claim_ride_push_jobs(integer),public.ride_push_allowed(uuid),public.process_ride_notification_timers() from public,anon,authenticated,service_role;
grant execute on function public.claim_ride_push_jobs(integer),public.ride_push_allowed(uuid),public.process_ride_notification_timers() to service_role;
create extension if not exists pg_cron;
select cron.schedule('gachita-ride-notification-timers','* * * * *','select public.process_ride_notification_timers();');
commit;
