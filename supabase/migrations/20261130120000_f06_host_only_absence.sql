begin;

-- F-06 변경 (2026.11.30, 송원교): 탑승을 확인하지 않은 사람의 "왔어요 / 안 왔어요"는 방장만 체크한다.
-- 202610130000_f04_f05_f06.sql 의 answer_absence 에 방장 확인 한 줄만 더했다. 권한(grant)은 그대로 유지된다.
create or replace function companion_private.answer_absence(p_ride_id uuid, p_user_id uuid, p_present boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_ride public.rides%rowtype;
begin
  if v_user is null then raise insufficient_privilege; end if;
  if p_present is null or p_user_id is null or p_user_id = v_user then raise exception 'absence_invalid'; end if;
  select * into v_ride from public.rides where id = p_ride_id for update;
  if not found then raise exception 'ride_missing'; end if;
  if v_ride.host_id <> v_user then raise exception 'host_only'; end if;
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

commit;
