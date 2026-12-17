-- Run in Supabase SQL Editor before publishing account.html.
-- Public listing photos are readable by visitors; writes are limited to the owner's folder.

alter table public.companies
  add column if not exists owner_id uuid references auth.users(id),
  add column if not exists photo_url text,
  add column if not exists contact_email text;

alter table public.products
  add column if not exists owner_id uuid references auth.users(id),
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

  if applicant_email is null then
    return new;
  end if;

  if applicant_email !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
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

create or replace function public.claim_existing_listings()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, pg_temp
as $$
declare
  applicant_email text;
  company_count integer;
  product_count integer;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required';
  end if;

  if coalesce((auth.jwt()->>'email_verified')::boolean, false) is not true then
    return jsonb_build_object('companies', 0, 'products', 0);
  end if;

  applicant_email := lower(trim(auth.jwt()->>'email'));
  if applicant_email is null or applicant_email = '' then
    return jsonb_build_object('companies', 0, 'products', 0);
  end if;

  update public.companies c
  set owner_id = auth.uid()
  where c.owner_id is null
    and exists (
      select 1 from public.applicant_notification_contacts contact
      where contact.entity_table = 'companies'
        and contact.entity_id = c.id::text
        and lower(contact.email) = applicant_email
    );
  get diagnostics company_count = row_count;

  update public.products p
  set owner_id = auth.uid()
  where p.owner_id is null
    and exists (
      select 1 from public.applicant_notification_contacts contact
      where contact.entity_table = 'products'
        and contact.entity_id = p.id::text
        and lower(contact.email) = applicant_email
    );
  get diagnostics product_count = row_count;

  return jsonb_build_object('companies', company_count, 'products', product_count);
end;
$$;

revoke all on function public.claim_existing_listings() from public, anon, authenticated;
grant execute on function public.claim_existing_listings() to authenticated;

alter table public.companies enable row level security;
alter table public.products enable row level security;
create index if not exists companies_owner_id_idx on public.companies (owner_id) where owner_id is not null;
create index if not exists products_owner_id_idx on public.products (owner_id) where owner_id is not null;

drop policy if exists companies_cabinet_public_read on public.companies;
create policy companies_cabinet_public_read on public.companies
for select to anon, authenticated using (status = 'approved');
drop policy if exists companies_cabinet_owner_read on public.companies;
create policy companies_cabinet_owner_read on public.companies
for select to authenticated using (owner_id = (select auth.uid()));
drop policy if exists companies_cabinet_owner_insert on public.companies;
create policy companies_cabinet_owner_insert on public.companies
for insert to authenticated with check (
  owner_id = (select auth.uid()) and status = 'pending'
);
drop policy if exists companies_cabinet_owner_insert_guard on public.companies;
create policy companies_cabinet_owner_insert_guard on public.companies
as restrictive for insert to authenticated with check (
  owner_id = (select auth.uid()) and status = 'pending'
);
drop policy if exists companies_cabinet_owner_update on public.companies;
create policy companies_cabinet_owner_update on public.companies
for update to authenticated using (
  owner_id = (select auth.uid()) and status in ('pending', 'rejected')
) with check (
  owner_id = (select auth.uid()) and status = 'pending'
);
drop policy if exists companies_cabinet_owner_update_guard on public.companies;
create policy companies_cabinet_owner_update_guard on public.companies
as restrictive for update to authenticated using (
  owner_id = (select auth.uid()) and status in ('pending', 'rejected')
) with check (
  owner_id = (select auth.uid()) and status = 'pending'
);

drop policy if exists products_cabinet_public_read on public.products;
create policy products_cabinet_public_read on public.products
for select to anon, authenticated using (status = 'approved');
drop policy if exists products_cabinet_owner_read on public.products;
create policy products_cabinet_owner_read on public.products
for select to authenticated using (owner_id = (select auth.uid()));
drop policy if exists products_cabinet_owner_insert on public.products;
create policy products_cabinet_owner_insert on public.products
for insert to authenticated with check (
  owner_id = (select auth.uid()) and status = 'pending'
);
drop policy if exists products_cabinet_owner_insert_guard on public.products;
create policy products_cabinet_owner_insert_guard on public.products
as restrictive for insert to authenticated with check (
  owner_id = (select auth.uid()) and status = 'pending'
);
drop policy if exists products_cabinet_owner_update on public.products;
create policy products_cabinet_owner_update on public.products
for update to authenticated using (
  owner_id = (select auth.uid()) and status in ('pending', 'rejected')
) with check (
  owner_id = (select auth.uid()) and status = 'pending'
);
drop policy if exists products_cabinet_owner_update_guard on public.products;
create policy products_cabinet_owner_update_guard on public.products
as restrictive for update to authenticated using (
  owner_id = (select auth.uid()) and status in ('pending', 'rejected')
) with check (
  owner_id = (select auth.uid()) and status = 'pending'
);

create table if not exists public.listing_change_requests (
  id uuid primary key default gen_random_uuid(),
  entity_table text not null check (entity_table in ('companies', 'products')),
  listing_id text not null,
  owner_id uuid not null references auth.users(id),
  payload jsonb not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_at timestamptz not null default now()
);

create unique index if not exists listing_change_requests_one_pending_per_listing
on public.listing_change_requests (entity_table, listing_id)
where status = 'pending';

alter table public.listing_change_requests enable row level security;
revoke all on table public.listing_change_requests from public, anon, authenticated;
grant select, insert on table public.listing_change_requests to authenticated;

drop policy if exists listing_change_requests_owner_read on public.listing_change_requests;
create policy listing_change_requests_owner_read on public.listing_change_requests
for select to authenticated using (owner_id = (select auth.uid()));
drop policy if exists listing_change_requests_owner_insert on public.listing_change_requests;
create policy listing_change_requests_owner_insert on public.listing_change_requests
for insert to authenticated with check (
  owner_id = (select auth.uid())
  and status = 'pending'
  and (
    (
      entity_table = 'companies'
      and exists (
        select 1 from public.companies c
        where c.id::text = listing_id
          and c.owner_id = (select auth.uid())
          and c.status = 'approved'
      )
    )
    or (
      entity_table = 'products'
      and exists (
      select 1 from public.products p
      where p.id::text = listing_id
        and p.owner_id = (select auth.uid())
        and p.status = 'approved'
      )
    )
  )
);

create or replace function public.approve_listing_change_request(request_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare
  change_request public.listing_change_requests%rowtype;
  affected integer;
begin
  select * into change_request
  from public.listing_change_requests
  where id = request_id and status = 'pending'
  for update;

  if not found then
    raise exception 'Pending change request not found';
  end if;

  if change_request.entity_table = 'companies' then
    update public.companies set
      name = coalesce(change_request.payload->>'name', name),
      category = coalesce(change_request.payload->>'category', category),
      sale_type = coalesce(change_request.payload->>'sale_type', sale_type),
      region = coalesce(change_request.payload->>'region', region),
      address = coalesce(change_request.payload->>'address', address),
      phone = coalesce(change_request.payload->>'phone', phone),
      website = coalesce(change_request.payload->>'website', website),
      telegram = coalesce(change_request.payload->>'telegram', telegram),
      description = coalesce(change_request.payload->>'description', description),
      photo_url = coalesce(change_request.payload->>'photo_url', photo_url)
    where id::text = change_request.listing_id
      and owner_id = change_request.owner_id
      and status = 'approved';
  else
    update public.products set
      title = coalesce(change_request.payload->>'title', title),
      category = coalesce(change_request.payload->>'category', category),
      price = coalesce(change_request.payload->>'price', price),
      region = coalesce(change_request.payload->>'region', region),
      seller_name = coalesce(change_request.payload->>'seller_name', seller_name),
      phone = coalesce(change_request.payload->>'phone', phone),
      description = coalesce(change_request.payload->>'description', description),
      photo_url = coalesce(change_request.payload->>'photo_url', photo_url)
    where id::text = change_request.listing_id
      and owner_id = change_request.owner_id
      and status = 'approved';
  end if;

  get diagnostics affected = row_count;
  if affected <> 1 then
    raise exception 'The approved listing no longer exists or is not owned by the requester';
  end if;

  update public.listing_change_requests
  set status = 'approved'
  where id = request_id;
end;
$$;

create or replace function public.reject_listing_change_request(request_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
begin
  update public.listing_change_requests
  set status = 'rejected'
  where id = request_id and status = 'pending';

  if not found then
    raise exception 'Pending change request not found';
  end if;
end;
$$;

revoke all on function public.approve_listing_change_request(uuid) from public, anon, authenticated;
revoke all on function public.reject_listing_change_request(uuid) from public, anon, authenticated;
grant execute on function public.approve_listing_change_request(uuid) to postgres, service_role;
grant execute on function public.reject_listing_change_request(uuid) to postgres, service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('listing-photos', 'listing-photos', true, 8388608, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists listing_photos_public_read on storage.objects;
create policy listing_photos_public_read on storage.objects
for select to anon, authenticated using (bucket_id = 'listing-photos');
drop policy if exists listing_photos_owner_insert on storage.objects;
create policy listing_photos_owner_insert on storage.objects
for insert to authenticated with check (
  bucket_id = 'listing-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);
drop policy if exists listing_photos_owner_update on storage.objects;
create policy listing_photos_owner_update on storage.objects
for update to authenticated using (
  bucket_id = 'listing-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
) with check (
  bucket_id = 'listing-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);
drop policy if exists listing_photos_owner_delete on storage.objects;
create policy listing_photos_owner_delete on storage.objects
for delete to authenticated using (
  bucket_id = 'listing-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

-- Review listing_change_requests in Supabase, then run:
-- select public.approve_listing_change_request('<request UUID>');
-- or select public.reject_listing_change_request('<request UUID>');
-- Existing published listings remain unchanged until approved.
