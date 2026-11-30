-- Run once in Supabase > SQL Editor (30 Nov 2026).
-- Optional "only match me with people at my university", with the university email confirmed by a code.
-- The code is emailed by the matching Apps Script (sendUniversityCodes, every minute).

alter table public.profiles
  add column if not exists university_email text,
  add column if not exists university_verified_at timestamptz,
  add column if not exists same_university_only boolean not null default false;

-- Pending codes. No policies, so people can't read or change this table directly;
-- they go through the two functions below, and the Apps Script uses the secret key.
create table if not exists public.university_codes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  code text not null,
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  attempts int not null default 0,
  requests_today int not null default 1,
  day date not null default current_date
);
alter table public.university_codes enable row level security;

-- People can't set their own confirmed university email; only the functions below can.
create or replace function public.protect_university_fields() returns trigger language plpgsql as $$
begin
  if coalesce(current_setting('asr.uni_ok', true), '') <> '1' and coalesce(auth.role(), '') in ('authenticated', 'anon') then
    if tg_op = 'INSERT' then
      new.university_email := null; new.university_verified_at := null;
    else
      new.university_email := old.university_email; new.university_verified_at := old.university_verified_at;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists profiles_protect_university on public.profiles;
create trigger profiles_protect_university before insert or update on public.profiles
  for each row execute function public.protect_university_fields();

-- Looks like a university address: ends in .ac.uk, .edu, or .ac / .edu plus a country code.
create or replace function public.is_university_email(addr text) returns boolean language sql immutable as $$
  select lower(coalesce(addr, '')) ~ '^[^@[:space:]]+@[^@[:space:]]+\.(ac|edu)(\.[a-z]{2})?$'
$$;

-- Ask for a code to be emailed to a university address.
create or replace function public.request_university_code(addr text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text := lower(trim(coalesce(addr, ''))); r public.university_codes; c text;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'message', 'Please sign in first.'); end if;
  if not public.is_university_email(a) then
    return jsonb_build_object('ok', false, 'message', 'Please use a university email address, for example one ending in .ac.uk or .edu.');
  end if;
  select * into r from public.university_codes where user_id = auth.uid();
  if found and r.created_at > now() - interval '1 minute' then
    return jsonb_build_object('ok', false, 'message', 'We’ve just sent a code. Please wait a minute before asking for another.');
  end if;
  if found and r.day = current_date and r.requests_today >= 5 then
    return jsonb_build_object('ok', false, 'message', 'That’s the limit for today. Please try again tomorrow.');
  end if;
  c := lpad(((('x' || encode(gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
  insert into public.university_codes as u (user_id, email, code, created_at, sent_at, attempts, requests_today, day)
  values (auth.uid(), a, c, now(), null, 0, 1, current_date)
  on conflict (user_id) do update set email = excluded.email, code = excluded.code, created_at = now(), sent_at = null,
    attempts = 0, requests_today = case when u.day = current_date then u.requests_today + 1 else 1 end, day = current_date;
  return jsonb_build_object('ok', true, 'email', a);
end $$;

-- Type in the code to confirm the university email.
create or replace function public.confirm_university_code(given text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.university_codes;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'message', 'Please sign in first.'); end if;
  select * into r from public.university_codes where user_id = auth.uid();
  if not found then return jsonb_build_object('ok', false, 'message', 'Please ask for a code first.'); end if;
  if r.created_at < now() - interval '1 hour' then return jsonb_build_object('ok', false, 'message', 'That code has run out. Please ask for a new one.'); end if;
  if r.attempts >= 5 then return jsonb_build_object('ok', false, 'message', 'Too many tries. Please ask for a new code.'); end if;
  if regexp_replace(coalesce(given, ''), '\D', '', 'g') <> r.code then
    update public.university_codes set attempts = attempts + 1 where user_id = auth.uid();
    return jsonb_build_object('ok', false, 'message', 'That code didn’t work. Check you typed the newest one.');
  end if;
  perform set_config('asr.uni_ok', '1', true);
  update public.profiles set university_email = r.email, university_verified_at = now(), university = split_part(r.email, '@', 2)
    where id = auth.uid();
  perform set_config('asr.uni_ok', '', true);
  delete from public.university_codes where user_id = auth.uid();
  return jsonb_build_object('ok', true, 'email', r.email);
end $$;

-- People who signed in with a university address have already confirmed it with the sign-in code.
create or replace function public.use_signin_university_email() returns jsonb
language plpgsql security definer set search_path = public as $$
declare e text := lower(coalesce(auth.jwt() ->> 'email', ''));
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'message', 'Please sign in first.'); end if;
  if not public.is_university_email(e) then return jsonb_build_object('ok', false, 'message', 'The email you signed in with isn’t a university address.'); end if;
  perform set_config('asr.uni_ok', '1', true);
  update public.profiles set university_email = e, university_verified_at = now(), university = split_part(e, '@', 2) where id = auth.uid();
  perform set_config('asr.uni_ok', '', true);
  return jsonb_build_object('ok', true, 'email', e);
end $$;

revoke all on function public.request_university_code(text) from public, anon;
revoke all on function public.confirm_university_code(text) from public, anon;
revoke all on function public.use_signin_university_email() from public, anon;
grant execute on function public.request_university_code(text) to authenticated;
grant execute on function public.confirm_university_code(text) to authenticated;
grant execute on function public.use_signin_university_email() to authenticated;
