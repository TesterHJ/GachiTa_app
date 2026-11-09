-- QA: 기존 사용자 2명(A=먼저 가입, B=나중 가입)으로 가장해서 RPC/RLS 동작을 확인한다.
-- 결과는 마지막에 예외(QA_RESULT)로 출력한다. 예외로 끝나므로 트랜잭션 전체가 롤백되어 팀 DB에 남는 데이터는 없다.

do $$
declare
  a uuid; b uuid; r uuid; v text; n int := 0; qa_out text := '';
  tomorrow timestamptz := date_trunc('day', now() at time zone 'Asia/Seoul') + interval '1 day 10 hours';

begin
  select id into a from auth.users order by created_at limit 1;
  select id into b from auth.users order by created_at offset 1 limit 1;

  -- 사용자 전환: 역할 + JWT sub
  perform set_config('role', 'authenticated', true);

  -- A로 전환
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);

  -- DB-01~06: create_ride 입력 검증
  begin perform public.create_ride('taxi','교통대 정문','충주역', now() - interval '1 hour', 2, ''); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 1 || ' | ' || 'DB-01 지난 시각으로 팟 생성' || ' | 기대: ' || 'ride_time_past' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow + interval '10 minutes', 2, ''); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 2 || ' | ' || 'DB-02 15분 단위 아닌 시각(10:10)' || ' | 기대: ' || 'ride_time_step' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow, 5, ''); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 3 || ' | ' || 'DB-03 모집 인원 5명' || ' | 기대: ' || 'ride_capacity' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.create_ride('taxi','충주역','충주역', tomorrow, 2, ''); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 4 || ' | ' || 'DB-04 출발지=도착지' || ' | 기대: ' || 'ride_same_place' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow + interval '8 days', 2, ''); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 5 || ' | ' || 'DB-05 8일 뒤 출발' || ' | 기대: ' || 'ride_date_range' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.create_ride('carpool','교통대 정문','충주역', tomorrow, 2, ''); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 6 || ' | ' || 'DB-06 카풀 카테고리' || ' | 기대: ' || 'ride_category_unavailable' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.create_ride('taxi','교통대 정문','충주역', tomorrow, 2, repeat('가',101)); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 7 || ' | ' || 'DB-07 조건 101자' || ' | 기대: ' || 'ride_condition_too_long' || ' | 실제: ' || coalesce((v)::text,'null');

  -- DB-08: 정상 생성
  begin r := public.create_ride('taxi','교통대 정문','충주역', tomorrow, 3, 'QA 테스트'); v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 8 || ' | ' || 'DB-08 정상 팟 생성(3명)' || ' | 기대: ' || 'created' || ' | 실제: ' || coalesce((v)::text,'null');

  -- DB-09: 방장 자동 참여
  select status into v from public.ride_memberships where ride_id = r and user_id = a;
  qa_out := qa_out || chr(10) || 9 || ' | ' || 'DB-09 방장이 approved 멤버로 등록' || ' | 기대: ' || 'approved' || ' | 실제: ' || coalesce((coalesce(v,'(없음)'))::text,'null');

  -- DB-10: 모집 중 팟 3개 제한
  begin
    for i in 1..3 loop
      perform public.create_ride('taxi','교통대 정문','충주역', tomorrow + (i * interval '15 minutes'), 2, '');
    end loop;
    v := 'created';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 10 || ' | ' || 'DB-10 모집 중 팟 4개째 생성' || ' | 기대: ' || 'ride_host_limit' || ' | 실제: ' || coalesce((v)::text,'null');

  -- B로 전환
  perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);

  select count(*) into n from public.rides where id = r;
  qa_out := qa_out || chr(10) || 11 || ' | ' || 'DB-11 다른 사용자가 모집 중 팟 조회' || ' | 기대: ' || '1' || ' | 실제: ' || coalesce((n::text)::text,'null');

  begin perform public.list_ride_profiles(array[r]); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 12 || ' | ' || 'DB-12 다른 사용자가 참여자 프로필 조회' || ' | 기대: ' || 'ok' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.list_ride_applicants(r); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 13 || ' | ' || 'DB-13 방장 아닌 사용자가 신청자 목록 조회' || ' | 기대: ' || 'host_only' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.send_ride_message(r, '참여 전 메시지'); v := 'sent';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 14 || ' | ' || 'DB-14 참여 전 채팅 전송' || ' | 기대: ' || '거부' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.request_join(r); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 15 || ' | ' || 'DB-15 참여 신청' || ' | 기대: ' || 'ok' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.request_join(r); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 16 || ' | ' || 'DB-16 같은 팟에 중복 참여 신청' || ' | 기대: ' || '거부' || ' | 실제: ' || coalesce((v)::text,'null');

  -- A로 전환: 신청자 확인 후 승인
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  begin v := public.list_ride_applicants(r)::text;
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 17 || ' | ' || 'DB-17 방장이 신청자 목록 조회' || ' | 기대: ' || 'B 포함' || ' | 실제: ' || coalesce(( case when v like '%' || b || '%' then 'B 포함' else v end)::text,'null');

  begin perform public.approve_applicant(r, b); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 18 || ' | ' || 'DB-18 방장이 신청 승인' || ' | 기대: ' || 'ok' || ' | 실제: ' || coalesce((v)::text,'null');

  -- B로 전환: 승인 후 채팅
  perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);
  begin perform public.send_ride_message(r, 'QA 승인 후 메시지'); v := 'sent';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 19 || ' | ' || 'DB-19 승인 후 채팅 전송' || ' | 기대: ' || 'sent' || ' | 실제: ' || coalesce((v)::text,'null');

  select count(*) into n from public.ride_messages where ride_id = r;
  qa_out := qa_out || chr(10) || 20 || ' | ' || 'DB-20 승인 멤버가 채팅 읽기' || ' | 기대: ' || '1 이상' || ' | 실제: ' || coalesce((n::text)::text,'null');

  begin perform public.approve_applicant(r, b); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 21 || ' | ' || 'DB-21 방장 아닌 사용자가 승인 시도' || ' | 기대: ' || '거부' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.cancel_ride(r); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 22 || ' | ' || 'DB-22 방장 아닌 사용자가 팟 취소' || ' | 기대: ' || '거부' || ' | 실제: ' || coalesce((v)::text,'null');

  begin perform public.leave_ride(r); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 23 || ' | ' || 'DB-23 참여자가 팟 나가기' || ' | 기대: ' || 'ok' || ' | 실제: ' || coalesce((v)::text,'null');

  -- A로 전환: 팟 취소
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  begin perform public.cancel_ride(r); v := 'ok';
  exception when others then v := sqlerrm; end;
  qa_out := qa_out || chr(10) || 24 || ' | ' || 'DB-24 방장이 팟 취소' || ' | 기대: ' || 'ok' || ' | 실제: ' || coalesce((v)::text,'null');

  raise exception 'QA_RESULT%', qa_out;
end $$;

