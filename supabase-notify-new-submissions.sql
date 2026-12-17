create extension if not exists pg_net;

create or replace function public.notify_new_submission()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, vault, net, pg_temp
as $$
declare
  webhook_secret text;
  item_name text;
  item_category text;
  item_region text;
  item_phone text;
  item_email text;
begin
  if new.status is distinct from 'pending' then
    return new;
  end if;

  select decrypted_secret into webhook_secret
  from vault.decrypted_secrets
  where name = 'submission_notification_webhook_secret'
  limit 1;

  if webhook_secret is null then
    raise warning 'Vault secret submission_notification_webhook_secret is not configured';
    return new;
  end if;

  item_name := coalesce(to_jsonb(new)->>'name', to_jsonb(new)->>'title', 'Новая заявка');
  item_category := to_jsonb(new)->>'category';
  item_region := to_jsonb(new)->>'region';
  item_phone := to_jsonb(new)->>'phone';
  select email into item_email
  from public.applicant_notification_contacts
  where entity_table = tg_table_name
    and entity_id = to_jsonb(new)->>'id';

  perform net.http_post(
    url := 'https://oufgkfqmbdvotxjbsler.supabase.co/functions/v1/notify-new-submission',
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'x-submission-webhook-secret', webhook_secret
    ),
    body := jsonb_build_object(
      'table', tg_table_name,
      'item_name', item_name,
      'category', item_category,
      'region', item_region,
      'phone', item_phone,
      'contact_email', item_email
    )
  );

  return new;
end;
$$;

revoke all on function public.notify_new_submission() from public, anon, authenticated;

drop trigger if exists notify_new_company_submission on public.companies;
create trigger notify_new_company_submission
after insert on public.companies
for each row execute function public.notify_new_submission();

drop trigger if exists notify_new_product_submission on public.products;
create trigger notify_new_product_submission
after insert on public.products
for each row execute function public.notify_new_submission();
