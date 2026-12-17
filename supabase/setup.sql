create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  email text not null,
  display_name text not null default '',
  avatar_data text,
  role text not null default 'user' check (role in ('user', 'admin')),
  created_at timestamptz not null default now()
);

alter table public.profiles add column if not exists email text;
alter table public.profiles add column if not exists display_name text not null default '';
alter table public.profiles add column if not exists avatar_data text;
do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
    where conname = 'profiles_avatar_data_size_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_avatar_data_size_check
      check (avatar_data is null or pg_catalog.length(avatar_data) <= 225000);
  end if;
end
$$;
update public.profiles p
set email = lower(u.email)
from auth.users u
where p.id = u.id and p.email is null and u.email is not null;
update public.profiles p
set display_name = coalesce(
  nullif(pg_catalog.btrim(u.raw_user_meta_data ->> 'display_name'), ''),
  nullif(pg_catalog.btrim(u.raw_user_meta_data ->> 'full_name'), ''),
  nullif(pg_catalog.btrim(u.raw_user_meta_data ->> 'name'), ''),
  pg_catalog.split_part(u.email, '@', 1)
)
from auth.users u
where p.id = u.id and (p.display_name is null or p.display_name = '');
alter table public.profiles drop column if exists username;
alter table public.profiles alter column email set not null;
create unique index if not exists profiles_email_idx on public.profiles (email);

create table if not exists public.decks (
  id text primary key check (id ~ '^[a-z0-9]+$'),
  owner uuid not null references auth.users (id) on delete cascade,
  title text not null default 'Sans titre',
  shared boolean not null default false,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists decks_owner_updated_idx
  on public.decks (owner, updated_at desc);
create index if not exists decks_shared_idx
  on public.decks (shared) where shared;

create table if not exists public.images (
  id text primary key check (id ~ '^[a-z0-9]+$'),
  owner uuid not null references auth.users (id) on delete cascade,
  data text not null,
  created_at timestamptz not null default now()
);

create or replace function public.is_carteo_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role = 'admin'
  );
$$;

create or replace function public.is_carteo_image_shared(image_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.decks d
    where d.shared
      and (
        pg_catalog.jsonb_path_exists(
          d.payload,
          '$.cards[*].bgImg ? (@ == $image_id)'::jsonpath,
          pg_catalog.jsonb_build_object('image_id', pg_catalog.to_jsonb(image_id))
        )
        or pg_catalog.jsonb_path_exists(
          d.payload,
          '$.cards[*].els[*].img ? (@ == $image_id)'::jsonpath,
          pg_catalog.jsonb_build_object('image_id', pg_catalog.to_jsonb(image_id))
        )
        or pg_catalog.jsonb_path_exists(
          d.payload,
          '$.cards[*].els[*].reveal.img ? (@ == $image_id)'::jsonpath,
          pg_catalog.jsonb_build_object('image_id', pg_catalog.to_jsonb(image_id))
        )
      )
  );
$$;

create or replace function public.create_carteo_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.email is null or pg_catalog.strpos(new.email, '@') < 2 then
    raise exception 'A valid email is required for a Carteo profile';
  end if;

  insert into public.profiles (id, email, display_name)
  values (
    new.id,
    pg_catalog.lower(pg_catalog.btrim(new.email)),
    coalesce(
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'display_name'), ''),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'full_name'), ''),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'name'), ''),
      pg_catalog.split_part(new.email, '@', 1)
    )
  );
  return new;
end;
$$;

create or replace function public.update_carteo_profile_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.profiles
  set email = pg_catalog.lower(pg_catalog.btrim(new.email))
  where id = new.id;
  return new;
end;
$$;

drop trigger if exists on_carteo_user_created on auth.users;
create trigger on_carteo_user_created
  after insert on auth.users
  for each row execute function public.create_carteo_profile();

drop trigger if exists on_carteo_user_email_updated on auth.users;
create trigger on_carteo_user_email_updated
  after update of email on auth.users
  for each row
  when (old.email is distinct from new.email)
  execute function public.update_carteo_profile_email();

create or replace function public.set_carteo_user_role(
  target_user_id uuid,
  new_role text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_role text;
begin
  if not public.is_carteo_admin() then
    raise exception 'Administrator permission required';
  end if;
  if new_role not in ('user', 'admin') then
    raise exception 'Invalid role';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(719402611);

  select role into old_role
  from public.profiles
  where id = target_user_id
  for update;

  if not found then
    raise exception 'User profile not found';
  end if;
  if target_user_id = (select auth.uid()) and new_role = 'user' then
    raise exception 'You cannot remove your own administrator permission';
  end if;
  if old_role = 'admin' and new_role = 'user'
     and (select pg_catalog.count(*) from public.profiles where role = 'admin') <= 1 then
    raise exception 'The last administrator cannot be demoted';
  end if;

  update public.profiles set role = new_role where id = target_user_id;
end;
$$;

alter table public.profiles enable row level security;
alter table public.decks enable row level security;
alter table public.images enable row level security;

drop policy if exists "Profiles visible to self and admins" on public.profiles;
create policy "Profiles visible to self and admins"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Users update their own profile" on public.profiles;
create policy "Users update their own profile"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

drop policy if exists "Decks visible to owners, admins, and public links" on public.decks;
create policy "Decks visible to owners, admins, and public links"
  on public.decks for select to anon, authenticated
  using (shared or owner = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Owners and admins create decks" on public.decks;
create policy "Owners and admins create decks"
  on public.decks for insert to authenticated
  with check (owner = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Owners and admins update decks" on public.decks;
create policy "Owners and admins update decks"
  on public.decks for update to authenticated
  using (owner = (select auth.uid()) or (select public.is_carteo_admin()))
  with check (owner = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Owners and admins delete decks" on public.decks;
create policy "Owners and admins delete decks"
  on public.decks for delete to authenticated
  using (owner = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Images visible to owners, admins, and public shares" on public.images;
create policy "Images visible to owners, admins, and public shares"
  on public.images for select to anon, authenticated
  using (
    owner = (select auth.uid())
    or (select public.is_carteo_admin())
    or (select public.is_carteo_image_shared(id))
  );

drop policy if exists "Owners and admins create images" on public.images;
create policy "Owners and admins create images"
  on public.images for insert to authenticated
  with check (owner = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Owners and admins update images" on public.images;
create policy "Owners and admins update images"
  on public.images for update to authenticated
  using (owner = (select auth.uid()) or (select public.is_carteo_admin()))
  with check (owner = (select auth.uid()) or (select public.is_carteo_admin()));

drop policy if exists "Owners and admins delete images" on public.images;
create policy "Owners and admins delete images"
  on public.images for delete to authenticated
  using (owner = (select auth.uid()) or (select public.is_carteo_admin()));

revoke all on function public.is_carteo_admin() from public, anon;
revoke all on function public.is_carteo_image_shared(text) from public;
grant execute on function public.is_carteo_image_shared(text) to anon, authenticated;
grant execute on function public.is_carteo_admin() to anon, authenticated;
revoke all on function public.set_carteo_user_role(uuid, text) from public, anon;
grant execute on function public.set_carteo_user_role(uuid, text) to authenticated;

grant usage on schema public to anon, authenticated;
grant select on public.profiles to authenticated;
grant update (display_name, avatar_data) on public.profiles to authenticated;
grant select, insert, update, delete on public.decks to authenticated;
grant select on public.decks to anon;
grant select, insert, update, delete on public.images to authenticated;
grant select on public.images to anon;
