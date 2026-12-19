-- Profiles without a name (users added from the Supabase dashboard) get one from their email,
-- so orders and printouts always show the salesperson.
create or replace function private.name_from_email(e text) returns text
language sql immutable set search_path = '' as $$
  select initcap(replace(replace(split_part(coalesce(e, ''), '@', 1), '.', ' '), '_', ' '))
$$;
create or replace function private.sanitize_profile() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.email := lower(btrim(new.email));
  new.full_name := private.clean_line(new.full_name);
  if coalesce(new.full_name, '') = '' then new.full_name := private.name_from_email(new.email); end if;
  return new;
end $$;
update public.profiles set full_name = private.name_from_email(email) where coalesce(full_name, '') = '';
update public.orders o set salesperson_name = p.full_name from public.profiles p
  where p.id = o.salesperson_id and coalesce(o.salesperson_name, '') = '';
