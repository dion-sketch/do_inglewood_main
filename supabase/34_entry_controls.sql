-- DO INGLEWOOD — Four-way entry and trustworthy live controls
-- Safe to run after 33_biz_parking_link.sql.

alter table di_businesses add column if not exists inglewood_dollars_active boolean not null default false;
alter table di_businesses add column if not exists inglewood_dollars_updated_at timestamptz;
grant select (inglewood_dollars_active, offers_parking) on di_businesses to anon, authenticated;
grant update (inglewood_dollars_active, inglewood_dollars_updated_at) on di_businesses to authenticated;

alter table di_parking add column if not exists walk_minutes integer;
alter table di_parking add column if not exists walk_distance_meters integer;
alter table di_parking add column if not exists walk_venue text;
alter table di_parking add column if not exists walk_verified_at timestamptz;
alter table di_parking add column if not exists walk_source text;
alter table di_parking drop constraint if exists di_parking_walk_nonnegative;
alter table di_parking add constraint di_parking_walk_nonnegative check (
  (walk_minutes is null or walk_minutes >= 0) and
  (walk_distance_meters is null or walk_distance_meters >= 0)
);

-- Route verification is administered by the backend, never self-asserted.
revoke update (walk_minutes, walk_distance_meters, walk_venue, walk_verified_at, walk_source)
  on di_parking from authenticated, anon;
