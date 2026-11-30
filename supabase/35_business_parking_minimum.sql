-- DO INGLEWOOD — Parking is business-only, with a 3-space minimum.
-- Existing production parking was empty when this migration was introduced.

alter table public.di_parking alter column business_id set not null;
alter table public.di_parking alter column spots_total set not null;

alter table public.di_parking drop constraint if exists di_parking_business_minimum;
alter table public.di_parking add constraint di_parking_business_minimum
  check (spots_total >= 3);

drop policy if exists di_parking_self_add on public.di_parking;
create policy di_parking_self_add on public.di_parking for insert to authenticated
  with check (
    claimed_by = (select auth.uid()) and approved = false and is_active = true
    and exists (
      select 1 from public.di_businesses b
      where b.id = business_id
        and b.claimed_by = (select auth.uid())
        and b.approved = true
    )
  );

drop policy if exists di_parking_owner_update on public.di_parking;
create policy di_parking_owner_update on public.di_parking for update to authenticated
  using (claimed_by = (select auth.uid()))
  with check (
    claimed_by = (select auth.uid())
    and exists (
      select 1 from public.di_businesses b
      where b.id = business_id
        and b.claimed_by = (select auth.uid())
        and b.approved = true
    )
  );
