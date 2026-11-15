-- Apply only after an authorized deployment of dispatch-ride-push.
-- Vault: ride_push_url = the deployed F-09 function URL.
-- Vault: ride_push_secret = that function's PUSH_DISPATCH_SECRET.
-- Never commit actual URLs containing credentials or secret values.
begin;
do $$ begin
  if to_regprocedure('public.notification_module_version()') is null then
    raise exception 'Apply the F-09 migration first';
  end if;
  if (select count(*) from vault.decrypted_secrets where name='ride_push_url' and decrypted_secret<>'')<>1
    or (select count(*) from vault.decrypted_secrets where name='ride_push_secret' and decrypted_secret<>'')<>1 then
    raise exception 'Configure exactly one ride_push_url and ride_push_secret in Vault';
  end if;
end $$;
create extension if not exists pg_net with schema extensions;
select cron.schedule('gachita-ride-push','* * * * *',$job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name='ride_push_url'),
    headers := jsonb_build_object('Content-Type','application/json','x-dispatch-secret',
      (select decrypted_secret from vault.decrypted_secrets where name='ride_push_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000
  );
$job$);
commit;
