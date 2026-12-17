-- Deploy supabase/functions/notify-applicant-status before enabling status notifications.
-- Configure Edge Function secrets: RESEND_API_KEY, STATUS_NOTIFICATION_FROM,
-- and STATUS_NOTIFICATION_WEBHOOK_SECRET. Store the same webhook secret in Supabase Vault
-- under the name status_notification_webhook_secret.

create extension if not exists pg_net;

alter table public.companies
  add column if not exists contact_email text;

alter table public.products
  add column if not exists contact_email text;

create table if not exists public.applicant_notification_contacts (
  entity_table text not null check (entity_table in ('companies', 'products')),
  entity_id text not null,
  email text not null,
  primary key (entity_table, entity_id)
);

alter table public.applicant_notification_contacts enable row level security;
revoke all on table public.applicant_notification_contacts from public, anon, authenticated;

create or replace function public.capture_applicant_contact()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare
  applicant_email text;
  row_id text;
begin
  applicant_email := nullif(trim(new.contact_email), '');
  row_id := to_jsonb(new)->>'id';

  if applicant_email is null or applicant_email !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
    raise exception 'A valid contact email is required';
  end if;

  if row_id is null then
    raise exception 'The submitted row has no id';
  end if;

  insert into public.applicant_notification_contacts (entity_table, entity_id, email)
  values (tg_table_name, row_id, applicant_email)
  on conflict (entity_table, entity_id) do update set email = excluded.email;

  new.contact_email := null;
  return new;
end;
$$;

revoke all on function public.capture_applicant_contact() from public, anon, authenticated;

drop trigger if exists capture_company_applicant_contact on public.companies;
create trigger capture_company_applicant_contact
before insert on public.companies
for each row execute function public.capture_applicant_contact();

drop trigger if exists capture_product_applicant_contact on public.products;
create trigger capture_product_applicant_contact
before insert on public.products
for each row execute function public.capture_applicant_contact();

create or replace function public.notify_applicant_status_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, vault, net, pg_temp
as $$
declare
  applicant_email text;
  webhook_secret text;
  item_name text;
begin
  if new.status is not distinct from old.status
     or new.status not in ('approved', 'rejected') then
    return new;
  end if;

  select email into applicant_email
  from public.applicant_notification_contacts
  where entity_table = tg_table_name
    and entity_id = to_jsonb(new)->>'id';

  if applicant_email is null then
    raise warning 'No applicant email is stored for % row %', tg_table_name, to_jsonb(new)->>'id';
    return new;
  end if;

  select decrypted_secret into webhook_secret
  from vault.decrypted_secrets
  where name = 'status_notification_webhook_secret'
  limit 1;

  if webhook_secret is null then
    raise warning 'Vault secret status_notification_webhook_secret is not configured';
    return new;
  end if;

  item_name := coalesce(to_jsonb(new)->>'name', to_jsonb(new)->>'title', 'заявка');

  perform net.http_post(
    url := 'https://oufgkfqmbdvotxjbsler.supabase.co/functions/v1/notify-applicant-status',
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'x-status-webhook-secret', webhook_secret
    ),
    body := jsonb_build_object(
      'table', tg_table_name,
      'status', new.status,
      'item_name', item_name,
      'contact_email', applicant_email
    )
  );

  return new;
end;
$$;

revoke all on function public.notify_applicant_status_change() from public, anon, authenticated;

drop trigger if exists notify_company_applicant_status on public.companies;
create trigger notify_company_applicant_status
after update of status on public.companies
for each row execute function public.notify_applicant_status_change();

drop trigger if exists notify_product_applicant_status on public.products;
create trigger notify_product_applicant_status
after update of status on public.products
for each row execute function public.notify_applicant_status_change();
