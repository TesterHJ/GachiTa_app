-- 2026-11-02 팀 DB(gachita-dev)에서 지운 rides SELECT 정책 2개의 원래 정의 (되돌릴 때 사용).
-- 모든 팟을 공개로 읽게 해서 list_ride_profiles가 403(권한 없음)을 내던 원인이었다.
create policy "Enable select for own rides" on public.rides for select to authenticated using (true);
create policy "Public read rides" on public.rides for select to public using (true);
