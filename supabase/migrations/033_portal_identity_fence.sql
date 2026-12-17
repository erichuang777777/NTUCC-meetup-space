-- Serialize each Portal employee's registration and suspension cancellation.
begin;
create table public.portal_user_fences (
 user_id uuid primary key,
 min_version bigint not null check(min_version>=0)
);
alter table public.portal_user_fences enable row level security;
revoke all on public.portal_user_fences from public,anon,authenticated;
grant all on public.portal_user_fences to service_role;

create function public.register_portal_event_versioned(p_user uuid,p_event uuid,p_name text,p_cancel boolean,p_version bigint)
returns jsonb language plpgsql security definer set search_path=public as $$
declare e public_events;r event_registrations;begin
 if p_version is null or p_version<0 then raise exception 'PORTAL_IDENTITY_REVOKED';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,0));
 if exists(select 1 from portal_user_fences where user_id=p_user and min_version>p_version) then raise exception 'PORTAL_IDENTITY_REVOKED';end if;
 select * into e from public_events where id=p_event for no key update;
 if not found or e.audience<>'portal' or not e.is_published then raise exception 'EVENT_NOT_FOUND';end if;
 select * into r from event_registrations where event_id=p_event and portal_user_id=p_user for update;
 if p_cancel then
  if now()>=e.starts_at then raise exception 'EVENT_STARTED';end if;
  if r.id is not null and r.status='registered' then
   update event_registrations set status='cancelled',ticket_token=null,updated_at=now() where id=r.id;
   perform promote_event_waitlist(p_event);
  end if;
  return jsonb_build_object('status','cancelled','id',r.id);
 end if;
 if e.status<>'scheduled' then raise exception 'EVENT_CANCELLED';end if;
 if now()<e.registration_opens_at or now()>=e.registration_closes_at then raise exception 'REGISTRATION_CLOSED';end if;
 if r.status='registered' then return jsonb_build_object('status','registered','id',r.id);end if;
 if (select count(*) from event_registrations where event_id=p_event and status='registered')>=e.capacity then raise exception 'EVENT_FULL';end if;
 if r.id is null then
  insert into event_registrations(event_id,portal_user_id,status,applicant_name,organization,eligibility_status)
   values(p_event,p_user,'registered',p_name,'臺大癌醫','approved') returning * into r;
 else
  update event_registrations set status='registered',applicant_name=p_name,eligibility_status='approved',updated_at=now()
   where id=r.id returning * into r;
 end if;
 return jsonb_build_object('status','registered','id',r.id);
end$$;
revoke all on function public.register_portal_event_versioned(uuid,uuid,text,boolean,bigint) from public,anon,authenticated;
grant execute on function public.register_portal_event_versioned(uuid,uuid,text,boolean,bigint) to service_role;

create function public.cancel_portal_future_registrations_versioned(p_user uuid,p_min_version bigint)
returns integer language plpgsql security definer set search_path=public as $$
declare e record;n integer:=0;begin
 if p_min_version is null or p_min_version<0 then raise exception 'PORTAL_IDENTITY_REVOKED';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,0));
 insert into portal_user_fences(user_id,min_version) values(p_user,p_min_version)
  on conflict(user_id) do update set min_version=greatest(portal_user_fences.min_version,excluded.min_version);
 for e in select pe.id from public_events pe join event_registrations r on r.event_id=pe.id
  where r.portal_user_id=p_user and r.status='registered' and pe.starts_at>now() order by pe.id loop
  perform 1 from public_events where id=e.id for no key update;
  update event_registrations set status='cancelled',ticket_token=null,updated_at=now()
   where event_id=e.id and portal_user_id=p_user and status='registered';
  perform promote_event_waitlist(e.id);
  n:=n+1;
 end loop;
 return n;
end$$;
revoke all on function public.cancel_portal_future_registrations_versioned(uuid,bigint) from public,anon,authenticated;
grant execute on function public.cancel_portal_future_registrations_versioned(uuid,bigint) to service_role;

-- Old bridge callers use version zero and cannot bypass a later suspension fence.
create or replace function public.register_portal_event(p_user uuid,p_event uuid,p_name text,p_cancel boolean default false)
returns jsonb language plpgsql security definer set search_path=public as $$begin
 return register_portal_event_versioned(p_user,p_event,p_name,p_cancel,0);
end$$;
create or replace function public.cancel_portal_future_registrations(p_user uuid)
returns integer language plpgsql security definer set search_path=public as $$begin
 return cancel_portal_future_registrations_versioned(p_user,0);
end$$;
commit;
