-- QA: 실제 사용자 2명으로 가장해서 팟 생성 검증, 참여 신청·승인, 채팅, 취소 권한을 확인한다.
--   A = 모집 중인 팟이 가장 적은 사용자(방장 역할), B = A가 아닌 사용자(참여자 역할)
-- 결과는 마지막에 QA_RESULT 예외 메시지로 출력한다. 예외로 끝나므로 트랜잭션 전체가 롤백되어 DB에 남는 데이터는 없다.
do $$
declare
  a uuid; b uuid; r uuid; r2 uuid; v text; n int := 0; qa_out text := '';
  tomorrow timestamptz := date_trunc('day', now() at time zone 'Asia/Seoul') + interval '1 day 10 hours';
  dawn timestamptz := (date_trunc('day', now() at time zone 'Asia/Seoul') + interval '2 days 30 minutes') at time zone 'Asia/Seoul';
begin
  select u.id into a from auth.users u join public.profiles p on p.id = u.id
    order by (select count(*) from public.rides x where x.host_id = u.id
              and x.status in ('recruiting', 'full') and x.departure_at > now()), u.created_at limit 1;
  select u.id into b from auth.users u join public.profiles p on p.id = u.id
    where u.id <> a order by u.created_at limit 1;
  perform set_config('role', 'authenticated', true);

  -- A (방장)
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  begin perform public.create_ride('taxi','교통대 정문','충주역', now() - interval '1 hour', 2, ''); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-01 | ride_time_past | ' || coalesce(v,'null');
  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow + interval '10 minutes', 2, ''); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-02 | ride_time_step | ' || coalesce(v,'null');
  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow, 5, ''); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-03 | ride_capacity | ' || coalesce(v,'null');
  begin perform public.create_ride('taxi','충주역','충주역', tomorrow, 2, ''); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-04 | ride_same_place | ' || coalesce(v,'null');
  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow + interval '8 days', 2, ''); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-05 | ride_date_range | ' || coalesce(v,'null');
  begin perform public.create_ride('carpool','교통대 정문','충주역', tomorrow, 2, ''); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-06 | ride_category_unavailable | ' || coalesce(v,'null');
  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow, 2, repeat('x',101)); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-07 | ride_condition_too_long | ' || coalesce(v,'null');
  begin r := public.create_ride('taxi','교통대 정문','충주역', tomorrow, 3, 'QA'); v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-08 | created | ' || coalesce(v,'null');
  select status into v from public.ride_memberships where ride_id = r and user_id = a;
  qa_out := qa_out || chr(10) || 'DB-09 | approved | ' || coalesce(v,'(none)');
  begin r2 := public.create_ride('taxi','교통대 정문','충주역', dawn, 2, 'QA'); v := 'created ' || to_char(dawn at time zone 'Asia/Seoul','MM-DD HH24:MI'); exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-25 | created 00:30 | ' || coalesce(v,'null');
  begin for i in 1..3 loop perform public.create_ride('taxi','교통대 정문','충주역', tomorrow + (i * interval '15 minutes'), 2, ''); end loop; v := 'created'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-10 | ride_host_limit | ' || coalesce(v,'null');

  -- B (참여자)
  perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);
  select count(*) into n from public.rides where id = r;
  qa_out := qa_out || chr(10) || 'DB-11 | 1 | ' || n;
  begin perform public.list_ride_profiles(array[r]); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-12 | ok | ' || coalesce(v,'null');
  begin perform public.list_ride_applicants(r); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-13 | host_only | ' || coalesce(v,'null');
  begin perform public.send_ride_message(r, 'pre'); v := 'sent'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-14 | reject | ' || coalesce(v,'null');
  begin perform public.request_join(r); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-15 | ok | ' || coalesce(v,'null');
  select status into v from public.ride_memberships where ride_id = r and user_id = b;
  qa_out := qa_out || chr(10) || 'DB-26 | pending | ' || coalesce(v,'(none)');
  begin perform public.request_join(r); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-16 | ok(idempotent) | ' || coalesce(v,'null');

  -- A: 신청자 확인 후 승인
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  begin v := public.list_ride_applicants(r)::text; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-17 | has B | ' || case when v like '%' || b || '%' then 'has B' else coalesce(v,'null') end;
  begin perform public.approve_applicant(r, b); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-18 | ok | ' || coalesce(v,'null');

  -- B: 승인 후
  perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);
  begin perform public.send_ride_message(r, 'QA after approve'); v := 'sent'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-19 | sent | ' || coalesce(v,'null');
  select count(*) into n from public.ride_messages where ride_id = r;
  qa_out := qa_out || chr(10) || 'DB-20 | >=1 | ' || n;
  begin perform public.approve_applicant(r, b); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-21 | reject | ' || coalesce(v,'null');
  begin perform public.cancel_ride(r); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-22 | reject | ' || coalesce(v,'null');
  begin perform public.leave_ride(r); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-23 | ok | ' || coalesce(v,'null');

  -- A: 팟 취소
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  begin perform public.cancel_ride(r); v := 'ok'; exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 'DB-24 | ok | ' || coalesce(v,'null');

  raise exception 'QA_RESULT%', qa_out;
end $$;
