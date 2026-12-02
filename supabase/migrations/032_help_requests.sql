begin;
-- F18 help_requests: expertise help requests matched to directory members. Incremental, runs after 001-029
-- (uses 014 notify, 015 member_directory_profiles/directory_blocked, 018 moderation + report_text_has_pii).
-- Writes go through netlify/functions/help-requests-api.ts (PII guard) -> service_role-only RPCs with an explicit p_actor.
-- Gated by is_feature_enabled('help_requests'); turning the flag off hides everything but deletes nothing.
insert into public.feature_flags(key,label,description) values
 ('help_requests','專長求助配對','同仁發求助並選專長標籤，通知名錄中歡迎請教且標籤相符的同仁')
on conflict do nothing;

create table public.help_requests (
 id uuid primary key default gen_random_uuid(),requester_id uuid not null references public.profiles(id) on delete cascade,
 title text not null check(length(btrim(title)) between 1 and 120),body text not null check(length(btrim(body)) between 1 and 2000),
 tags text[] not null check(cardinality(tags) between 1 and 5),
 status text not null default 'open' check(status in ('open','resolved','closed')),anonymous boolean not null default false,
 resolved_note text check(resolved_note is null or length(resolved_note)<=500),helpful_response_id uuid,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),resolved_at timestamptz
);
create index help_requests_status on public.help_requests(status,created_at desc);
create index help_requests_requester on public.help_requests(requester_id,created_at desc);
create index help_requests_tags on public.help_requests using gin(tags);
create table public.help_responses (
 id uuid primary key default gen_random_uuid(),request_id uuid not null references public.help_requests(id) on delete cascade,
 responder_id uuid not null references public.profiles(id) on delete cascade,
 body text not null check(length(btrim(body)) between 1 and 2000),created_at timestamptz not null default now()
);
create index help_responses_request on public.help_responses(request_id,created_at);
create index help_responses_responder_day on public.help_responses(responder_id,created_at desc);
alter table public.help_requests add constraint help_requests_helpful_fk foreign key(helpful_response_id) references public.help_responses(id) on delete set null;
-- Who was already told about which request (a user is never matched-notified twice for the same request).
create table public.help_request_notified (
 request_id uuid not null references public.help_requests(id) on delete cascade,user_id uuid not null references public.profiles(id) on delete cascade,
 created_at timestamptz not null default now(),primary key(request_id,user_id)
);
alter table public.help_requests enable row level security;
alter table public.help_responses enable row level security;
alter table public.help_request_notified enable row level security;
revoke all on public.help_requests,public.help_responses,public.help_request_notified from public,anon,authenticated;
grant all on public.help_requests,public.help_responses,public.help_request_notified to service_role;
-- Direct table access: requester (own rows) and admins only, and never the requester_id column, so an anonymous
-- request can not be traced even by an admin. Everybody else reads through list_help_requests()/get_help_request().
grant select(id,title,body,tags,status,anonymous,resolved_note,helpful_response_id,created_at,updated_at,resolved_at) on public.help_requests to authenticated;
create policy help_requests_read on public.help_requests for select to authenticated using(
 public.is_feature_enabled('help_requests') and public.is_verified() and (requester_id=auth.uid() or public.is_admin()));

-- ---- extend F5 moderation to help requests / responses ----
do $$declare c record;begin
 for c in select conrelid::regclass t,conname from pg_constraint where contype='c' and conrelid in('public.content_reports'::regclass,'public.content_moderation'::regclass)
  and pg_get_constraintdef(oid) like '%target_type%' loop
  execute format('alter table %s drop constraint %I',c.t,c.conname);
 end loop;
end$$;
alter table public.content_reports add constraint content_reports_target_type_check check(target_type in ('thread','reply','qa','pain_point','space','help_request','help_response'));
alter table public.content_moderation add constraint content_moderation_target_type_check check(target_type in ('thread','reply','qa','pain_point','space','help_request','help_response'));

create or replace function public.content_chain(p_type text,p_id uuid) returns table(t text,i uuid,a uuid) language sql stable security definer set search_path=public as $$
 select 'space'::text,s.id,s.owner_id from spaces s where p_type='space' and s.id=p_id
 union all select 'pain_point',p.id,p.proposer_id from pain_points p where p_type='pain_point' and p.id=p_id
 union all select 'qa',q.id,q.author_id from space_qa q where p_type='qa' and q.id=p_id
 union all select 'space',s.id,s.owner_id from space_qa q join spaces s on s.id=q.space_id where p_type='qa' and q.id=p_id
 union all select 'thread',th.id,th.author_id from discussion_threads th where p_type='thread' and th.id=p_id
 union all select 'space',s.id,s.owner_id from discussion_threads th join spaces s on s.id=th.space_id where p_type='thread' and th.id=p_id
 union all select 'reply',r.id,r.author_id from discussion_replies r where p_type='reply' and r.id=p_id
 union all select 'thread',th.id,th.author_id from discussion_replies r join discussion_threads th on th.id=r.thread_id where p_type='reply' and r.id=p_id
 union all select 'space',s.id,s.owner_id from discussion_replies r join discussion_threads th on th.id=r.thread_id join spaces s on s.id=th.space_id where p_type='reply' and r.id=p_id
 union all select 'help_request',h.id,h.requester_id from help_requests h where p_type='help_request' and h.id=p_id
 union all select 'help_response',x.id,x.responder_id from help_responses x where p_type='help_response' and x.id=p_id
 union all select 'help_request',h.id,h.requester_id from help_responses x join help_requests h on h.id=x.request_id where p_type='help_response' and x.id=p_id
$$;
create or replace function public.content_visible_to(p_type text,p_id uuid,p_viewer uuid) returns boolean language sql stable security definer set search_path=public as $$
 select not public.content_hidden_for(p_type,p_id,p_viewer) and case p_type
  when 'space' then exists(select 1 from spaces s where s.id=p_id and s.visibility='public')
  when 'pain_point' then exists(select 1 from pain_points where id=p_id)
  when 'qa' then exists(select 1 from space_qa q join spaces s on s.id=q.space_id where q.id=p_id and s.visibility='public')
  when 'thread' then exists(select 1 from discussion_threads t join spaces s on s.id=t.space_id where t.id=p_id and not t.is_hidden and (s.visibility='public' or s.owner_id=p_viewer))
  when 'reply' then exists(select 1 from discussion_replies r join discussion_threads t on t.id=r.thread_id join spaces s on s.id=t.space_id where r.id=p_id and not r.is_hidden and not t.is_hidden and (s.visibility='public' or s.owner_id=p_viewer))
  when 'help_request' then is_feature_enabled('help_requests') and exists(select 1 from help_requests h where h.id=p_id and (h.status<>'closed' or h.requester_id=p_viewer))
  when 'help_response' then is_feature_enabled('help_requests') and exists(select 1 from help_responses x join help_requests h on h.id=x.request_id where x.id=p_id and (h.status<>'closed' or h.requester_id=p_viewer))
  else false end
$$;
-- Anonymous help requests never expose their requester through the admin report preview.
create or replace function public.content_preview(p_type text,p_id uuid) returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce((select to_jsonb(x) from (
  select 'space' as type,s.id,s.title as title,left(s.summary,300) as body,s.owner_id as author_id,(select display_name from profiles where id=s.owner_id) as author_name,s.id as space_id from spaces s where p_type='space' and s.id=p_id
  union all select 'pain_point',p.id,p.title,left(p.scenario,300),p.proposer_id,(select display_name from profiles where id=p.proposer_id),null from pain_points p where p_type='pain_point' and p.id=p_id
  union all select 'qa',q.id,null,left(q.question_text,300),q.author_id,case when q.is_anonymous then '匿名同仁' else (select display_name from profiles where id=q.author_id) end,q.space_id from space_qa q where p_type='qa' and q.id=p_id
  union all select 'thread',t.id,t.title,left(t.body,300),t.author_id,(select display_name from profiles where id=t.author_id),t.space_id from discussion_threads t where p_type='thread' and t.id=p_id
  union all select 'reply',r.id,null,left(r.body,300),r.author_id,(select display_name from profiles where id=r.author_id),(select space_id from discussion_threads where id=r.thread_id) from discussion_replies r where p_type='reply' and r.id=p_id
  union all select 'help_request',h.id,h.title,left(h.body,300),case when h.anonymous then null else h.requester_id end,case when h.anonymous then '匿名同仁' else (select display_name from profiles where id=h.requester_id) end,null from help_requests h where p_type='help_request' and h.id=p_id
  union all select 'help_response',x.id,null,left(x.body,300),x.responder_id,(select display_name from profiles where id=x.responder_id),null from help_responses x where p_type='help_response' and x.id=p_id
 ) x),'{}'::jsonb)||jsonb_build_object('hidden',exists(select 1 from content_moderation where target_type=p_type and target_id=p_id and hidden))
$$;
-- report_content / moderate_content validate the target type with a hard-coded list: widen it in place.
do $$declare f text;d text;n text;begin
 foreach f in array array['public.report_content(text,uuid,text,text)','public.moderate_content(text,uuid,boolean,text)'] loop
  d:=pg_get_functiondef(f::regprocedure);
  n:=regexp_replace(d,'\(\s*''thread'',\s*''reply'',\s*''qa'',\s*''pain_point'',\s*''space''\s*\)','(''thread'',''reply'',''qa'',''pain_point'',''space'',''help_request'',''help_response'')','g');
  if n=d then raise exception 'could not widen target types of %',f;end if;
  execute n;
 end loop;
end$$;
create policy moderation_hide on public.help_requests as restrictive for select to authenticated using(not public.content_hidden_from_viewer('help_request',id));

-- ---- internal helpers ----
create function public.help_blocked(p_a uuid,p_b uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from contact_blocks where (owner_id=p_a and blocked_user_id=p_b) or (owner_id=p_b and blocked_user_id=p_a))$$;
-- Same normalization as the directory tags (trim, collapse whitespace, case-insensitive de-dup) with 1..5 tags of <=20 chars.
create function public.help_normalize_tags(p_tags text[]) returns text[] language plpgsql immutable set search_path=public as $$declare tags_v text[];t text;begin
 select coalesce(array_agg(tag order by first_pos),'{}') into tags_v from(
  select distinct on(lower(tag)) tag,first_pos from(
   select regexp_replace(btrim(x),'[[:space:]]+',' ','g') tag,ord first_pos from unnest(coalesce(p_tags,'{}')) with ordinality u(x,ord)) n
  where tag<>'' order by lower(tag),first_pos) d;
 if cardinality(tags_v) not between 1 and 5 then raise exception 'INVALID_TAGS';end if;
 foreach t in array tags_v loop if length(t)>20 then raise exception 'INVALID_TAGS';end if;end loop;
 return tags_v;
end$$;
-- True when the viewer may read the request: open/resolved for any verified member, closed only for the requester/admin; moderation applies.
create function public.help_request_visible(p_id uuid,p_viewer uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from help_requests h where h.id=p_id and (h.status<>'closed' or h.requester_id=p_viewer
   or exists(select 1 from profiles where id=p_viewer and role='admin' and passcode_verified)))
  and not public.content_hidden_for('help_request',p_id,p_viewer)
$$;
create function public.help_request_json(h public.help_requests,p_viewer uuid) returns jsonb language sql stable security definer set search_path=public as $$
 select jsonb_build_object('id',h.id,'title',h.title,'body',h.body,'tags',to_jsonb(h.tags),'status',h.status,'anonymous',h.anonymous,
  'requester_name',case when h.anonymous and h.requester_id is distinct from p_viewer then null else (select display_name from profiles where id=h.requester_id) end,
  'is_mine',h.requester_id is not distinct from p_viewer,'helpful_response_id',h.helpful_response_id,'resolved_note',h.resolved_note,
  'created_at',h.created_at,'updated_at',h.updated_at,'resolved_at',h.resolved_at)
$$;

-- ---- write RPCs (service_role only; called by help-requests-api after the PII guard). p_skip_pii mirrors a logged force_override. ----
create function public.create_help_request(p_actor uuid,p_title text,p_body text,p_tags text[],p_anonymous boolean default false,p_skip_pii boolean default false) returns jsonb
language plpgsql security definer set search_path=public as $$declare r help_requests;tags_v text[];t text:=btrim(coalesce(p_title,''));b text:=btrim(coalesce(p_body,''));m record;lt text[];notified integer:=0;
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not exists(select 1 from profiles where id=p_actor and passcode_verified) then raise exception 'MEMBER_REQUIRED';end if;
 if length(t) not between 1 and 120 or length(b) not between 1 and 2000 then raise exception 'INVALID_REQUEST';end if;
 tags_v:=help_normalize_tags(p_tags);
 if not coalesce(p_skip_pii,false) and report_text_has_pii(t||' '||b||' '||array_to_string(tags_v,' ')) then raise exception 'PII_DETECTED';end if;
 perform pg_advisory_xact_lock(hashtext('help_requests:'||p_actor::text));
 if (select count(*) from help_requests where requester_id=p_actor and created_at>now()-interval '1 day')>=10 then raise exception 'RATE_LIMITED';end if;
 insert into help_requests(requester_id,title,body,tags,anonymous) values(p_actor,t,b,tags_v,coalesce(p_anonymous,false)) returning * into r;
 -- matching, same transaction: listed + open_to_questions + verified members sharing >=1 tag; best overlap first, longest-unnotified first.
 if is_feature_enabled('member_directory') then
  select array_agg(lower(x)) into lt from unnest(tags_v) x;
  for m in select d.user_id from member_directory_profiles d join profiles p on p.id=d.user_id
   where d.listed and d.open_to_questions and p.passcode_verified and d.user_id<>p_actor and not help_blocked(d.user_id,p_actor)
    and exists(select 1 from unnest(d.expertise_tags) x where lower(x)=any(lt))
   order by (select count(distinct lower(x)) from unnest(d.expertise_tags) x where lower(x)=any(lt)) desc,
    (select max(n.created_at) from notifications n where n.user_id=d.user_id and n.type='help_request_match') asc nulls first,d.user_id
   limit 20 loop
   insert into help_request_notified(request_id,user_id) values(r.id,m.user_id) on conflict do nothing;
   if found then
    perform notify(m.user_id,'help_request_match','有人需要您的專長','標籤：'||array_to_string(tags_v,'、'),'#help_requests',jsonb_build_object('request_id',r.id));
    notified:=notified+1;
   end if;
  end loop;
 end if;
 return help_request_json(r,p_actor)||jsonb_build_object('notified',notified);
end$$;

create function public.update_help_request(p_actor uuid,p_id uuid,p_title text,p_body text,p_tags text[],p_skip_pii boolean default false) returns jsonb
language plpgsql security definer set search_path=public as $$declare r help_requests;tags_v text[];t text:=btrim(coalesce(p_title,''));b text:=btrim(coalesce(p_body,''));
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not exists(select 1 from profiles where id=p_actor and passcode_verified) then raise exception 'MEMBER_REQUIRED';end if;
 if length(t) not between 1 and 120 or length(b) not between 1 and 2000 then raise exception 'INVALID_REQUEST';end if;
 tags_v:=help_normalize_tags(p_tags);
 if not coalesce(p_skip_pii,false) and report_text_has_pii(t||' '||b||' '||array_to_string(tags_v,' ')) then raise exception 'PII_DETECTED';end if;
 select * into r from help_requests where id=p_id and requester_id=p_actor for update;
 if not found then raise exception 'REQUEST_NOT_FOUND';end if;
 if r.status<>'open' then raise exception 'NOT_OPEN';end if;
 update help_requests set title=t,body=b,tags=tags_v,updated_at=now() where id=p_id returning * into r;
 return help_request_json(r,p_actor);
end$$;

create function public.respond_to_help_request(p_actor uuid,p_request uuid,p_body text,p_skip_pii boolean default false) returns jsonb
language plpgsql security definer set search_path=public as $$declare r help_requests;x help_responses;b text:=btrim(coalesce(p_body,''));
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not exists(select 1 from profiles where id=p_actor and passcode_verified) then raise exception 'MEMBER_REQUIRED';end if;
 if length(b) not between 1 and 2000 then raise exception 'INVALID_RESPONSE';end if;
 if not coalesce(p_skip_pii,false) and report_text_has_pii(b) then raise exception 'PII_DETECTED';end if;
 select * into r from help_requests where id=p_request for update;
 if not found or not help_request_visible(p_request,p_actor) then raise exception 'REQUEST_NOT_FOUND';end if;
 if r.requester_id=p_actor then raise exception 'CANNOT_RESPOND_OWN';end if;
 if r.status<>'open' then raise exception 'NOT_OPEN';end if;
 if help_blocked(p_actor,r.requester_id) then raise exception 'BLOCKED';end if;
 perform pg_advisory_xact_lock(hashtext('help_responses:'||p_actor::text));
 if (select count(*) from help_responses where request_id=p_request)>=50 then raise exception 'RESPONSE_LIMIT';end if;
 if (select count(*) from help_responses where responder_id=p_actor and created_at>now()-interval '1 day')>=20 then raise exception 'RATE_LIMITED';end if;
 insert into help_responses(request_id,responder_id,body) values(p_request,p_actor,b) returning * into x;
 perform notify(r.requester_id,'help_response','您的求助有新回覆',(select display_name from profiles where id=p_actor),'#help_requests',jsonb_build_object('request_id',p_request));
 return jsonb_build_object('id',x.id,'request_id',x.request_id,'body',x.body,'created_at',x.created_at);
end$$;

create function public.resolve_help_request(p_actor uuid,p_id uuid,p_helpful uuid default null,p_note text default null,p_skip_pii boolean default false) returns jsonb
language plpgsql security definer set search_path=public as $$declare r help_requests;n text:=nullif(btrim(coalesce(p_note,'')),'');
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not exists(select 1 from profiles where id=p_actor and passcode_verified) then raise exception 'MEMBER_REQUIRED';end if;
 if length(n)>500 then raise exception 'INVALID_NOTE';end if;
 if n is not null and not coalesce(p_skip_pii,false) and report_text_has_pii(n) then raise exception 'PII_DETECTED';end if;
 select * into r from help_requests where id=p_id and requester_id=p_actor for update;
 if not found then raise exception 'REQUEST_NOT_FOUND';end if;
 if r.status<>'open' then raise exception 'NOT_OPEN';end if;
 if p_helpful is not null and not exists(select 1 from help_responses where id=p_helpful and request_id=p_id) then raise exception 'RESPONSE_NOT_FOUND';end if;
 update help_requests set status='resolved',helpful_response_id=p_helpful,resolved_note=n,resolved_at=now(),updated_at=now() where id=p_id returning * into r;
 return help_request_json(r,p_actor);
end$$;

create function public.close_help_request(p_actor uuid,p_id uuid) returns jsonb
language plpgsql security definer set search_path=public as $$declare r help_requests;
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not exists(select 1 from profiles where id=p_actor and passcode_verified) then raise exception 'MEMBER_REQUIRED';end if;
 select * into r from help_requests where id=p_id and requester_id=p_actor for update;
 if not found then raise exception 'REQUEST_NOT_FOUND';end if;
 if r.status<>'open' then raise exception 'NOT_OPEN';end if;
 update help_requests set status='closed',updated_at=now() where id=p_id returning * into r;
 return help_request_json(r,p_actor);
end$$;

-- ---- member reads (authenticated) ----
-- p_status: null/'' = open+resolved; 'open'|'resolved'; 'closed' = my / (admin: any) closed; 'mine' = all of my own.
-- Requester name is null for anonymous requests unless the viewer is the requester; requester_id is never returned.
create function public.list_help_requests(p_status text default null,p_tag text default null,p_query text default null,p_limit int default 20,p_offset int default 0)
returns table(id uuid,title text,body text,tags text[],status text,anonymous boolean,requester_name text,is_mine boolean,response_count bigint,helpful_response_id uuid,created_at timestamptz,resolved_at timestamptz,hidden boolean)
language plpgsql stable security definer set search_path=public as $$
declare me uuid:=auth.uid();q text:=nullif(btrim(coalesce(p_query,'')),'');pat text;st text:=nullif(btrim(coalesce(p_status,'')),'');adm boolean;
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 if st is not null and st not in ('open','resolved','closed','mine') then raise exception 'INVALID_STATUS';end if;
 adm:=is_admin();
 if q is not null then pat:='%'||replace(replace(replace(q,'\','\\'),'%','\%'),'_','\_')||'%';end if;
 return query select r.id,r.title,r.body,r.tags,r.status,r.anonymous,
   case when r.anonymous and r.requester_id<>me then null else (select p.display_name from profiles p where p.id=r.requester_id) end,
   r.requester_id=me,
   (select count(*) from help_responses x where x.request_id=r.id and not content_hidden_for('help_response',x.id,me)),
   r.helpful_response_id,r.created_at,r.resolved_at,
   exists(select 1 from content_moderation m where m.target_type='help_request' and m.target_id=r.id and m.hidden)
  from help_requests r
  where not content_hidden_for('help_request',r.id,me)
   and case when st is null then r.status in ('open','resolved')
            when st='mine' then r.requester_id=me
            when st='closed' then r.status='closed' and (r.requester_id=me or adm)
            else r.status=st end
   and (p_tag is null or p_tag='' or exists(select 1 from unnest(r.tags) x where lower(x)=lower(p_tag)))
   and (pat is null or r.title ilike pat or r.body ilike pat or exists(select 1 from unnest(r.tags) x where x ilike pat))
  order by r.created_at desc,r.id limit least(greatest(coalesce(p_limit,20),1),50) offset greatest(coalesce(p_offset,0),0);
end$$;

create function public.get_help_request(p_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare me uuid:=auth.uid();r help_requests;
begin
 if not is_feature_enabled('help_requests') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 select * into r from help_requests where id=p_id;
 if not found or not help_request_visible(p_id,me) then raise exception 'REQUEST_NOT_FOUND';end if;
 return help_request_json(r,me)||jsonb_build_object('responses',coalesce((select jsonb_agg(jsonb_build_object('id',x.id,'responder_id',x.responder_id,
   'responder_name',(select display_name from profiles where id=x.responder_id),'body',x.body,'created_at',x.created_at,
   'is_helpful',x.id=r.helpful_response_id,'is_mine',x.responder_id=me) order by x.created_at,x.id)
  from help_responses x where x.request_id=p_id and not content_hidden_for('help_response',x.id,me)),'[]'::jsonb));
end$$;

revoke all on function public.help_blocked(uuid,uuid),public.help_normalize_tags(text[]),public.help_request_visible(uuid,uuid),public.help_request_json(public.help_requests,uuid),
 public.create_help_request(uuid,text,text,text[],boolean,boolean),public.update_help_request(uuid,uuid,text,text,text[],boolean),
 public.respond_to_help_request(uuid,uuid,text,boolean),public.resolve_help_request(uuid,uuid,uuid,text,boolean),public.close_help_request(uuid,uuid),
 public.list_help_requests(text,text,text,int,int),public.get_help_request(uuid) from public,anon,authenticated;
grant execute on function public.create_help_request(uuid,text,text,text[],boolean,boolean),public.update_help_request(uuid,uuid,text,text,text[],boolean),
 public.respond_to_help_request(uuid,uuid,text,boolean),public.resolve_help_request(uuid,uuid,uuid,text,boolean),public.close_help_request(uuid,uuid) to service_role;
grant execute on function public.list_help_requests(text,text,text,int,int),public.get_help_request(uuid) to authenticated,service_role;
commit;
