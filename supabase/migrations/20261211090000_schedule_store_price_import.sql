-- 024 / D1-017: refresh public retailer price lists daily without manual work.
-- The importer skips a source whose CSV has not changed (same SHA-256), so a
-- daily call only writes rows when a retailer publishes a new price list.
-- Configure in Vault: store_price_import_url (project URL) and
-- store_price_import_secret (same value as the function's
-- STORE_PRICE_IMPORT_SECRET). Missing configuration makes the job a no-op.
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;

-- 04:00 UTC = 05:00 in Belgrade (06:00 in summer time).
select cron.schedule('store-price-import', '0 4 * * *', $job$
  select net.http_post(
    url := rtrim(project.decrypted_secret, '/') || '/functions/v1/store-price-import',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-store-price-import-secret', token.decrypted_secret
    ),
    timeout_milliseconds := 150000
  )
  from vault.decrypted_secrets project, vault.decrypted_secrets token
  where project.name = 'store_price_import_url'
    and token.name = 'store_price_import_secret'
    and length(token.decrypted_secret) >= 32;
$job$);
