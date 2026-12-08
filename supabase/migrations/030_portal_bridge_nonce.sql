-- Portal assertions are short-lived and single-use. Only Netlify's service role may record nonces.
create table public.portal_request_nonces (
 nonce text primary key check(nonce ~ '^[0-9a-f]{32}$'),
 created_at timestamptz not null default now()
);
create index portal_request_nonces_created_at on public.portal_request_nonces(created_at);
alter table public.portal_request_nonces enable row level security;
revoke all on public.portal_request_nonces from public,anon,authenticated;
grant all on public.portal_request_nonces to service_role;

create function public.accept_portal_nonce(p_nonce text) returns boolean
language plpgsql security definer set search_path=public as $$
begin
 if p_nonce !~ '^[0-9a-f]{32}$' then return false;end if;
 delete from portal_request_nonces where created_at < now()-interval '1 day';
 insert into portal_request_nonces(nonce) values(p_nonce) on conflict do nothing;
 return found;
end$$;
revoke all on function public.accept_portal_nonce(text) from public,anon,authenticated;
grant execute on function public.accept_portal_nonce(text) to service_role;
