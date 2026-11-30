-- Lock down owner, claim, reservation, parking, and photo flows.

-- Businesses: public fields stay readable; private/admin fields do not.
alter table public.di_businesses enable row level security;
revoke all on public.di_businesses from anon, authenticated;
grant select (id,name,category,tags,address,phone,website,google_place_id,rating,rating_count,
  price_level,avg_per_person,hours,review_quote,tier,special,member_deal,booking_url,
  reservation_provider,featured,game_day_special,inglewood_dollars_active,offers_parking,
  claimed_by,photo_url,photos,menu,latitude,longitude,is_active,approved,is_inglewood,
  live_status,live_status_date) on public.di_businesses to anon, authenticated;
grant insert (id,name,category,address,hours,phone,website,review_quote,tier,is_large,approved,
  is_active,business_license,booking_url,reservation_provider,notify_email,claimed_by)
  on public.di_businesses to authenticated;
grant update (name,category,address,hours,phone,website,price_level,avg_per_person,review_quote,
  special,member_deal,game_day_special,menu,booking_url,reservation_provider,notify_email,
  photo_url,photos,live_status,live_status_date,inglewood_dollars_active,
  inglewood_dollars_updated_at,offers_parking)
  on public.di_businesses to authenticated;

drop policy if exists di_businesses_read on public.di_businesses;
drop policy if exists di_businesses_owner_update on public.di_businesses;
drop policy if exists di_businesses_self_add on public.di_businesses;
create policy di_businesses_read on public.di_businesses for select to public
  using ((approved is true and is_active is true) or claimed_by = (select auth.uid()));
create policy di_businesses_owner_update on public.di_businesses for update to authenticated
  using (claimed_by = (select auth.uid()) and approved is true)
  with check (claimed_by = (select auth.uid()) and approved is true);
create policy di_businesses_self_add on public.di_businesses for insert to authenticated
  with check (
    claimed_by = (select auth.uid()) and approved is false and is_active is true
    and coalesce(is_large,false) is false and coalesce(tier,1) = 1
    and nullif(btrim(business_license),'') is not null
    and coalesce(inglewood_dollars_active,false) is false
    and coalesce(offers_parking,false) is false
  );

create or replace function public.di_validate_business_program_flags()
returns trigger language plpgsql set search_path = public, pg_temp as $$
begin
  if (new.inglewood_dollars_active or new.offers_parking)
     and (new.approved is not true or nullif(btrim(new.business_license),'') is null) then
    raise exception 'An approved business with a business license is required for program participation';
  end if;
  return new;
end;
$$;
drop trigger if exists di_business_program_flags on public.di_businesses;
create trigger di_business_program_flags before insert or update of inglewood_dollars_active, offers_parking
  on public.di_businesses for each row execute function public.di_validate_business_program_flags();
revoke all on function public.di_validate_business_program_flags() from public, anon, authenticated;

create or replace function public.di_my_business()
returns setof public.di_businesses language sql stable security definer
set search_path = public, pg_temp as $$
  select * from public.di_businesses where claimed_by = (select auth.uid()) limit 1
$$;
revoke all on function public.di_my_business() from public, anon;
grant execute on function public.di_my_business() to authenticated;

-- Claims: signed-in users may submit only their own attested claim.
alter table public.di_claims add column if not exists business_license text;
alter table public.di_claims alter column user_id set not null;
alter table public.di_claims alter column business_id set not null;
alter table public.di_claims alter column status set not null;
alter table public.di_claims alter column attested set not null;
alter table public.di_claims alter column attested set default false;
alter table public.di_claims drop constraint if exists di_claims_status_check;
alter table public.di_claims add constraint di_claims_status_check check (status in ('pending','approved','rejected'));
alter table public.di_claims drop constraint if exists di_claims_tier_check;
alter table public.di_claims add constraint di_claims_tier_check check (requested_tier between 1 and 4);
create unique index if not exists di_claims_one_pending
  on public.di_claims (business_id,user_id) where status='pending';
revoke all on public.di_claims from anon, authenticated;
grant select on public.di_claims to authenticated;
grant insert (business_id,user_id,requested_tier,status,contact_email,contact_phone,
  contact_first_name,contact_last_name,role,proof_photo_url,attested,booking_url,
  reservation_provider,business_license) on public.di_claims to authenticated;
drop policy if exists di_claims_insert_any on public.di_claims;
drop policy if exists di_claims_owner_read on public.di_claims;
drop policy if exists di_claims_read_own on public.di_claims;
create policy di_claims_insert_own on public.di_claims for insert to authenticated
  with check (
    user_id=(select auth.uid()) and status='pending' and attested is true
    and nullif(btrim(business_license),'') is not null
    and exists (select 1 from public.di_businesses b
      where b.id=business_id and (b.claimed_by is null or b.claimed_by=(select auth.uid())))
  );
create policy di_claims_read_own on public.di_claims for select to authenticated
  using (user_id=(select auth.uid()));

create or replace function public.di_admin_resolve_claim(p_claim_id uuid, p_approve boolean)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare c public.di_claims; result jsonb;
begin
  select * into c from public.di_claims where id=p_claim_id for update;
  if not found then raise exception 'Claim not found'; end if;
  if c.status <> 'pending' then raise exception 'Claim already resolved'; end if;
  if p_approve then
    if c.user_id is null or nullif(btrim(c.business_license),'') is null then
      raise exception 'Claim is missing required identity or license data';
    end if;
    update public.di_businesses set
      claimed_by=c.user_id,
      tier=greatest(1,least(4,coalesce(c.requested_tier,1))),
      approved=true,
      business_license=c.business_license,
      booking_url=coalesce(c.booking_url,booking_url),
      reservation_provider=coalesce(c.reservation_provider,reservation_provider),
      notify_email=coalesce(c.contact_email,notify_email)
    where id=c.business_id and (claimed_by is null or claimed_by=c.user_id);
    if not found then raise exception 'Business is already claimed or missing'; end if;
    update public.di_claims set status='approved' where id=p_claim_id;
  else
    update public.di_claims set status='rejected' where id=p_claim_id;
  end if;
  select to_jsonb(x) into result from (select id,business_id,user_id,requested_tier,status from public.di_claims where id=p_claim_id) x;
  return result;
end;
$$;
revoke all on function public.di_admin_resolve_claim(uuid,boolean) from public, anon, authenticated;
grant execute on function public.di_admin_resolve_claim(uuid,boolean) to service_role;

-- Reservations: require login, complete data, and a future/non-past date.
alter table public.di_reservations alter column business_id set not null;
alter table public.di_reservations alter column user_id set not null;
alter table public.di_reservations alter column customer_name set not null;
alter table public.di_reservations alter column customer_phone set not null;
alter table public.di_reservations alter column party_size set not null;
alter table public.di_reservations alter column resv_date set not null;
alter table public.di_reservations alter column resv_time set not null;
alter table public.di_reservations alter column status set not null;
alter table public.di_reservations drop constraint if exists di_resv_status_check;
alter table public.di_reservations add constraint di_resv_status_check check (status in ('requested','confirmed','declined','cancelled'));
alter table public.di_reservations drop constraint if exists di_resv_party_check;
alter table public.di_reservations add constraint di_resv_party_check check (party_size between 1 and 50);

create or replace function public.di_validate_reservation()
returns trigger language plpgsql set search_path = public, pg_temp as $$
begin
  if tg_op='INSERT' then
    if new.user_id <> (select auth.uid()) or new.status <> 'requested' then
      raise exception 'Reservation identity/status is invalid';
    end if;
    if new.resv_date < current_date then raise exception 'Reservation date cannot be in the past'; end if;
    if nullif(btrim(new.customer_name),'') is null or nullif(btrim(new.customer_phone),'') is null
       or nullif(btrim(new.resv_time),'') is null then raise exception 'Reservation details are required'; end if;
  end if;
  return new;
end;
$$;
drop trigger if exists di_validate_reservation_trigger on public.di_reservations;
create trigger di_validate_reservation_trigger before insert on public.di_reservations
  for each row execute function public.di_validate_reservation();
revoke all on function public.di_validate_reservation() from public, anon, authenticated;

revoke all on public.di_reservations from anon, authenticated;
grant select on public.di_reservations to authenticated;
grant insert (business_id,user_id,customer_name,customer_phone,customer_email,party_size,
  resv_date,resv_time,status,note) on public.di_reservations to authenticated;
grant update (status) on public.di_reservations to authenticated;
drop policy if exists di_resv_insert on public.di_reservations;
drop policy if exists di_resv_owner_update on public.di_reservations;
drop policy if exists di_resv_requester_cancel on public.di_reservations;
drop policy if exists di_resv_select on public.di_reservations;
create policy di_resv_insert on public.di_reservations for insert to authenticated
  with check (user_id=(select auth.uid()) and status='requested');
create policy di_resv_select on public.di_reservations for select to authenticated
  using (user_id=(select auth.uid()) or exists (
    select 1 from public.di_businesses b where b.id=business_id and b.claimed_by=(select auth.uid())
  ));
create policy di_resv_owner_update on public.di_reservations for update to authenticated
  using (status='requested' and exists (
    select 1 from public.di_businesses b where b.id=business_id and b.claimed_by=(select auth.uid())
  ))
  with check (status in ('confirmed','declined') and exists (
    select 1 from public.di_businesses b where b.id=business_id and b.claimed_by=(select auth.uid())
  ));
create policy di_resv_requester_cancel on public.di_reservations for update to authenticated
  using (user_id=(select auth.uid()) and status in ('requested','confirmed'))
  with check (user_id=(select auth.uid()) and status='cancelled');

-- Parking: businesses only, minimum three spaces, verification fields admin-controlled.
alter table public.di_parking drop constraint if exists di_parking_spots_total_check;
alter table public.di_parking add constraint di_parking_spots_total_check check (spots_total >= 3);
alter table public.di_parking drop constraint if exists di_parking_spots_available_check;
alter table public.di_parking add constraint di_parking_spots_available_check
  check (spots_available is null or spots_available between 0 and spots_total);
alter table public.di_parking drop constraint if exists di_parking_status_check;
alter table public.di_parking add constraint di_parking_status_check check (status in ('open','going','full'));
revoke all on public.di_parking from anon, authenticated;
grant select on public.di_parking to anon, authenticated;
grant insert (name,address,latitude,longitude,price,spots_total,spots_available,available,
  notes,claimed_by,approved,is_active,status,status_date,status_updated_at,photo_url,business_id)
  on public.di_parking to authenticated;
grant update (name,address,latitude,longitude,price,spots_total,spots_available,available,
  notes,is_active,status,status_date,status_updated_at,photo_url) on public.di_parking to authenticated;
grant delete on public.di_parking to authenticated;
drop policy if exists di_parking_self_add on public.di_parking;
drop policy if exists di_parking_owner_update on public.di_parking;
create policy di_parking_self_add on public.di_parking for insert to authenticated
  with check (claimed_by=(select auth.uid()) and approved is false and is_active is true
    and spots_total >= 3 and exists (select 1 from public.di_businesses b
      where b.id=business_id and b.claimed_by=(select auth.uid()) and b.approved is true
        and nullif(btrim(b.business_license),'') is not null));
create policy di_parking_owner_update on public.di_parking for update to authenticated
  using (claimed_by=(select auth.uid()))
  with check (claimed_by=(select auth.uid()) and spots_total >= 3 and exists (
    select 1 from public.di_businesses b where b.id=business_id
      and b.claimed_by=(select auth.uid()) and b.approved is true
      and nullif(btrim(b.business_license),'') is not null));

-- Business photo writes are restricted to the owner's business folder or own parking folder.
drop policy if exists "biz photos upload" on storage.objects;
drop policy if exists "biz photos update" on storage.objects;
create policy "biz photos upload" on storage.objects for insert to authenticated
with check (bucket_id='business-photos' and (
  exists (select 1 from public.di_businesses b
    where b.id=(storage.foldername(name))[1] and b.claimed_by=(select auth.uid()))
  or ((storage.foldername(name))[1]='parking' and (storage.foldername(name))[2]=(select auth.uid())::text)
));
create policy "biz photos update" on storage.objects for update to authenticated
using (bucket_id='business-photos' and (
  exists (select 1 from public.di_businesses b
    where b.id=(storage.foldername(name))[1] and b.claimed_by=(select auth.uid()))
  or ((storage.foldername(name))[1]='parking' and (storage.foldername(name))[2]=(select auth.uid())::text)
))
with check (bucket_id='business-photos' and (
  exists (select 1 from public.di_businesses b
    where b.id=(storage.foldername(name))[1] and b.claimed_by=(select auth.uid()))
  or ((storage.foldername(name))[1]='parking' and (storage.foldername(name))[2]=(select auth.uid())::text)
));
