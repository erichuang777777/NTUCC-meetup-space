-- Portal-only events reuse public_events and event_registrations. Existing public and member audiences are unchanged.
alter table public.public_events drop constraint public_events_audience_check;
alter table public.public_events add constraint public_events_audience_check check(audience in ('public','members','portal'));
alter table public.public_events add column registration_opens_at timestamptz;
alter table public.public_events add constraint portal_registration_window check
 (audience<>'portal' or (registration_opens_at is not null and registration_opens_at<registration_closes_at));

alter table public.event_registrations add column portal_user_id uuid;
alter table public.event_registrations drop constraint registration_identity;
alter table public.event_registrations add constraint registration_identity check
 (num_nonnulls(user_id,guest_token_hash,portal_user_id)=1);
create unique index event_registrations_portal_identity on public.event_registrations(event_id,portal_user_id)
 where portal_user_id is not null;

create function public.enforce_portal_event_boundary() returns trigger language plpgsql security definer set search_path=public as $$
declare audience_name text;begin
 select audience into audience_name from public_events where id=new.event_id;
 if (audience_name='portal')<>(new.portal_user_id is not null) then raise exception 'PORTAL_EVENT_BOUNDARY';end if;
 return new;
end$$;
create trigger enforce_portal_registration before insert or update on public.event_registrations
 for each row execute function public.enforce_portal_event_boundary();
revoke all on function public.enforce_portal_event_boundary() from public,anon,authenticated;

create table public.portal_event_topics (
 id uuid primary key default gen_random_uuid(),
 event_id uuid not null references public.public_events on delete restrict,
 author_id uuid not null,author_name text not null check(length(btrim(author_name)) between 1 and 100),
 title text not null check(length(btrim(title)) between 1 and 200),
 body text not null check(length(btrim(body)) between 1 and 10000),
 created_at timestamptz not null default now(),
 unique(event_id,author_id)
);
create index portal_event_topics_event on public.portal_event_topics(event_id,created_at,id);
create function public.enforce_portal_topic_audience() returns trigger language plpgsql security definer set search_path=public as $$begin
 if not exists(select 1 from public_events where id=new.event_id and audience='portal' and is_published) then
  raise exception 'EVENT_NOT_FOUND';
 end if;
 return new;
end$$;
create trigger enforce_portal_topic before insert or update on public.portal_event_topics
 for each row execute function public.enforce_portal_topic_audience();
revoke all on function public.enforce_portal_topic_audience() from public,anon,authenticated;
create table public.portal_event_replies (
 id uuid primary key default gen_random_uuid(),
 topic_id uuid not null references public.portal_event_topics on delete restrict,
 author_id uuid not null,author_name text not null check(length(btrim(author_name)) between 1 and 100),
 body text not null check(length(btrim(body)) between 1 and 10000),
 created_at timestamptz not null default now()
);
create index portal_event_replies_topic on public.portal_event_replies(topic_id,created_at,id);
alter table public.portal_event_topics enable row level security;
alter table public.portal_event_replies enable row level security;
revoke all on public.portal_event_topics,public.portal_event_replies from public,anon,authenticated;
grant all on public.portal_event_topics,public.portal_event_replies to service_role;

create function public.register_portal_event(p_user uuid,p_event uuid,p_name text,p_cancel boolean default false)
returns jsonb language plpgsql security definer set search_path=public as $$
declare e public_events;r event_registrations;begin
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
revoke all on function public.register_portal_event(uuid,uuid,text,boolean) from public,anon,authenticated;
grant execute on function public.register_portal_event(uuid,uuid,text,boolean) to service_role;

create function public.cancel_portal_future_registrations(p_user uuid)
returns integer language plpgsql security definer set search_path=public as $$
declare e record;n integer:=0;begin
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
revoke all on function public.cancel_portal_future_registrations(uuid) from public,anon,authenticated;
grant execute on function public.cancel_portal_future_registrations(uuid) to service_role;
