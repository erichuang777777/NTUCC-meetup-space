-- Keep Portal-only event content out of the existing member search RPC.
begin;
create or replace function public.global_search(p_query text,p_types text[] default null,p_limit int default 20,p_offset int default 0)
returns table(type text,id uuid,title text,snippet text,link text,created_at timestamptz,score double precision)
language plpgsql stable security definer set search_path=public,extensions as $$
declare me uuid:=auth.uid();q text:=btrim(coalesce(p_query,''));pat text;lim int:=least(greatest(coalesce(p_limit,20),1),50);off int:=greatest(coalesce(p_offset,0),0);
 dir boolean;tp boolean;
begin
 if not is_feature_enabled('global_search') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 if length(q)<2 then raise exception 'QUERY_TOO_SHORT';end if;
 if length(q)>100 then raise exception 'QUERY_TOO_LONG';end if;
 pat:='%'||replace(replace(replace(q,'\','\\'),'%','\%'),'_','\_')||'%';
 dir:=is_feature_enabled('member_directory');tp:=is_feature_enabled('talk_proposals');
 return query
 with src as(
  -- member announcements: RLS announcements_read = any verified member
  (select 'announcement'::text ty,a.id,a.title,a.content body,'#announcements'::text lk,a.created_at from announcements a
   where (p_types is null or 'announcement'=any(p_types)) and (a.title ilike pat or a.content ilike pat) order by a.created_at desc limit 200)
  union all
  -- public editorial announcements: published only
  (select 'announcement',a.id,a.title,a.content,'#events',a.created_at from public_announcements a
   where a.is_published and (p_types is null or 'announcement'=any(p_types)) and (a.title ilike pat or a.content ilike pat) order by a.created_at desc limit 200)
  union all
  -- events: published only; verified members may see both audiences (members-only is closed to anonymous callers, who cannot reach this RPC)
  (select 'event',e.id,e.title,btrim(e.description||' '||e.location),'#event/'||e.id,e.starts_at from public_events e
   where e.is_published and e.audience in ('public','members') and (p_types is null or 'event'=any(p_types)) and (e.title ilike pat or e.description ilike pat or e.location ilike pat) order by e.starts_at desc limit 200)
  union all
  -- spaces: public visibility only, not moderation-hidden for the caller (018)
  (select 'space',s.id,s.title,s.summary,'#project/'||s.id,s.created_at from spaces s
   where s.visibility='public' and (p_types is null or 'space'=any(p_types)) and (s.title ilike pat or s.summary ilike pat) and content_visible_to('space',s.id,me) order by s.created_at desc limit 200)
  union all
  -- threads: not hidden, parent space public or owned by caller, not moderation-hidden (same rule as thread_read policy + 018)
  (select 'thread',t.id,t.title,t.body,'#project/'||t.space_id||'/thread/'||t.id,t.created_at from discussion_threads t
   where not t.is_hidden and (p_types is null or 'thread'=any(p_types)) and (t.title ilike pat or t.body ilike pat) and content_visible_to('thread',t.id,me) order by t.created_at desc limit 200)
  union all
  -- replies: reply and parent thread not hidden, space rule as for threads; title is the parent thread title
  (select 'reply',r.id,t.title,r.body,'#project/'||t.space_id||'/thread/'||t.id,r.created_at from discussion_replies r join discussion_threads t on t.id=r.thread_id
   where not r.is_hidden and not t.is_hidden and (p_types is null or 'reply'=any(p_types)) and r.body ilike pat and content_visible_to('reply',r.id,me) order by r.created_at desc limit 200)
  union all
  -- pain points: any verified member, minus moderation-hidden
  (select 'pain_point',p.id,p.title,btrim(p.scenario||' '||coalesce(p.ideal_outcome,'')),'#pain',p.created_at from pain_points p
   where (p_types is null or 'pain_point'=any(p_types)) and (p.title ilike pat or p.scenario ilike pat or p.ideal_outcome ilike pat) and content_visible_to('pain_point',p.id,me) order by p.created_at desc limit 200)
  union all
  -- talk proposals: only accepted/scheduled (list_accepted_talks semantics); flag talk_proposals
  (select 'talk',t.id,t.title,t.abstract,'#talk_proposals',coalesce(t.reviewed_at,t.created_at) from talk_proposals t
   where tp and t.status in ('accepted','scheduled') and (p_types is null or 'talk'=any(p_types)) and (t.title ilike pat or t.abstract ilike pat) order by 6 desc limit 200)
  union all
  -- member directory: listed + verified + never across a contact block (search_member_directory semantics); flag member_directory
  (select 'member',d.user_id,p.display_name,btrim(d.bio||' '||array_to_string(d.expertise_tags,' ')||' '||d.question_topics),'#member_directory',d.updated_at from member_directory_profiles d join profiles p on p.id=d.user_id
   where dir and d.listed and p.passcode_verified and not directory_blocked(d.user_id) and (p_types is null or 'member'=any(p_types))
    and (p.display_name ilike pat or d.bio ilike pat or d.question_topics ilike pat or array_to_string(d.expertise_tags,' ') ilike pat) order by d.updated_at desc limit 200)
 )
 select s.ty,s.id,s.title,global_search_snippet(s.body,q),s.lk,s.created_at,
  (greatest(word_similarity(q,s.title),word_similarity(q,coalesce(s.body,'')))
   +case when s.title ilike pat then 1.0 else 0 end+case when coalesce(s.body,'') ilike pat then 0.5 else 0 end
   +0.3/(1+greatest(extract(epoch from now()-s.created_at),0)/86400/30))::double precision sc
 from src s order by sc desc,s.created_at desc,s.id limit lim offset off;
end$$;

-- Existing Meetup administration must not list Portal-only events.
create or replace function public.event_series_admin_events() returns jsonb language plpgsql stable security definer set search_path=public as $$begin
 if not is_feature_enabled('event_series') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'title',e.title,'starts_at',e.starts_at,'ends_at',e.ends_at,'is_published',e.is_published,'series_id',e.series_id) order by e.starts_at desc) from public_events e where e.audience<>'portal'),'[]');
end$$;

create or replace function public.event_archive_admin_list() returns jsonb language plpgsql stable security definer set search_path=public as $$begin
 if not is_feature_enabled('event_archive') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('event_id',e.id,'title',e.title,'starts_at',e.starts_at,'is_published',e.is_published,'has_archive',a.event_id is not null,'published',coalesce(a.published,false),
  'summary',a.summary,'highlights',coalesce(a.highlights,'[]'),'slides_links',coalesce(a.slides_links,'[]'),'related_space_ids',to_jsonb(coalesce(a.related_space_ids,'{}'))) order by e.starts_at desc)
  from public_events e left join event_archives a on a.event_id=e.id where e.audience<>'portal'),'[]');
end$$;

-- Portal events cannot enter legacy series or archive views, even by direct RPC.
alter table public.public_events add constraint portal_event_no_series check (audience<>'portal' or series_id is null);
create or replace function public.save_event_archive(p_event uuid,p_summary text,p_highlights jsonb,p_slides jsonb,p_related uuid[],p_publish boolean default false) returns jsonb language plpgsql security definer set search_path=public as $$declare a event_archives;s text:=btrim(coalesce(p_summary,''));begin
 if not is_feature_enabled('event_archive') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 if not exists(select 1 from public_events where id=p_event and audience<>'portal') then raise exception 'EVENT_NOT_FOUND';end if;
 p_highlights:=coalesce(p_highlights,'[]');p_slides:=coalesce(p_slides,'[]');p_related:=coalesce(p_related,'{}');
 perform event_archive_validate(s,p_highlights,p_slides,p_related);
 insert into event_archives(event_id,summary,highlights,slides_links,related_space_ids,published,published_at,updated_by,updated_at)
 values(p_event,s,p_highlights,p_slides,p_related,coalesce(p_publish,false),case when coalesce(p_publish,false) then now() end,auth.uid(),now())
 on conflict(event_id) do update set summary=excluded.summary,highlights=excluded.highlights,slides_links=excluded.slides_links,related_space_ids=excluded.related_space_ids,
  published=excluded.published,published_at=case when excluded.published then coalesce(event_archives.published_at,now()) else event_archives.published_at end,updated_by=auth.uid(),updated_at=now()
 returning * into a;
 return to_jsonb(a);
end$$;

create or replace function public.generate_event_archive_draft(p_event uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$declare e public_events;h jsonb;rel uuid[];begin
 if not is_feature_enabled('event_archive') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 select * into e from public_events where id=p_event and audience<>'portal';
 if not found then raise exception 'EVENT_NOT_FOUND';end if;
 select coalesce(jsonb_agg(t order by ord),'[]') into h from (
  select t,ord from (select distinct on (t) t,ord from (
   select ord::bigint,left(btrim(a->>'title')||case when btrim(coalesce(a->>'speaker',''))<>'' then '（'||btrim(a->>'speaker')||'）' else '' end,200) as t
    from jsonb_array_elements(e.agenda) with ordinality g(a,ord) where btrim(coalesce(a->>'title',''))<>''
   union all
   select 1000+row_number() over(order by tp.updated_at),left(btrim(tp.title),200) from talk_proposals tp where tp.scheduled_event_id=p_event and tp.status='scheduled') q order by t,ord) d
  order by ord limit 10) z;
 select coalesce(array_agg(id),'{}') into rel from (select distinct on (s.owner_id) s.id from talk_proposals tp join spaces s on s.owner_id=tp.proposer_id and s.visibility='public'
  where tp.scheduled_event_id=p_event and tp.status='scheduled' and not content_hidden_for('space',s.id,null) order by s.owner_id,s.created_at desc limit 20) r;
 return jsonb_build_object('summary',left(coalesce(e.description,''),3000),'highlights',h,'related_space_ids',to_jsonb(rel),'slides_links','[]'::jsonb);
end$$;

create or replace function public.event_archive_page(p_event uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$declare e public_events;a event_archives;f event_feedback_forms;cnt integer;fb jsonb:=null;spaces_j jsonb;photos_j jsonb:='[]';ser text;begin
 if not is_feature_enabled('event_archive') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 select * into e from public_events where id=p_event and is_published and audience<>'portal';
 if not found then raise exception 'ARCHIVE_NOT_FOUND';end if;
 select * into a from event_archives where event_id=p_event;
 if not found or (not a.published and not is_admin()) then raise exception 'ARCHIVE_NOT_FOUND';end if;
 select title into ser from event_series where id=e.series_id;
 -- content_hidden_for(..., null): hidden for everyone, so the page is identical for all members (admin preview included)
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'title',s.title,'summary',s.summary,'category_tag',s.category_tag,
   'qa',coalesce((select jsonb_agg(jsonb_build_object('id',q.id,'question_text',q.question_text,'speaker_reply',q.speaker_reply,'upvotes',q.upvotes) order by q.upvotes desc,q.created_at,q.id)
     from (select * from space_qa x where x.space_id=s.id and not content_hidden_for('qa',x.id,null) order by x.upvotes desc,x.created_at,x.id limit 5) q),'[]')) order by array_position(a.related_space_ids,s.id)),'[]') into spaces_j
  from spaces s where s.id=any(a.related_space_ids) and s.visibility='public' and not content_hidden_for('space',s.id,null);
 -- same rules as the public photo endpoint: published + consent + public_web, and the event itself is public
 if e.audience='public' then
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'url','/api/v1/event-photos/public/'||p.id) order by p.created_at desc,p.id),'[]') into photos_j
   from (select id,created_at from event_photos where event_id=p_event and status='published' and publication_consent and audience='public_web' order by created_at desc,id limit 24) p;
 end if;
 if is_feature_enabled('event_feedback') then
  select * into f from event_feedback_forms where event_id=p_event and published_at is not null;
  if found then
   select count(*) into cnt from event_feedback_responses where form_id=f.id;
   -- rating averages only from 3+ responses so a lone respondent cannot be inferred; never any text answers
   fb:=jsonb_build_object('response_count',cnt,'ratings',case when cnt<3 then '[]'::jsonb else coalesce((
    select jsonb_agg(jsonb_build_object('label',q->>'label','average',(select round(avg((r.answers->>(q->>'id'))::numeric),2) from event_feedback_responses r where r.form_id=f.id and r.answers ? (q->>'id')),
     'answered',(select count(*) from event_feedback_responses r where r.form_id=f.id and r.answers ? (q->>'id'))))
    from jsonb_array_elements(f.questions) q where q->>'type'='rating'),'[]') end);
  end if;
 end if;
 return jsonb_build_object('event',jsonb_build_object('id',e.id,'title',e.title,'description',e.description,'location',e.location,'starts_at',e.starts_at,'ends_at',e.ends_at,'audience',e.audience,'series_id',e.series_id,'series_title',ser),
  'agenda',e.agenda,'summary',a.summary,'highlights',a.highlights,'slides_links',a.slides_links,'published',a.published,'published_at',a.published_at,
  'spaces',spaces_j,'photos',photos_j,'feedback',fb);
end$$;

create or replace function public.list_event_archives(p_series uuid default null,p_query text default null,p_limit integer default 20,p_offset integer default 0) returns jsonb language plpgsql stable security definer set search_path=public as $$declare q text:=nullif(btrim(coalesce(p_query,'')),'');begin
 if not is_feature_enabled('event_archive') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 p_limit:=least(greatest(coalesce(p_limit,20),1),50);p_offset:=greatest(coalesce(p_offset,0),0);
 return coalesce((select jsonb_agg(to_jsonb(x) order by x.starts_at desc,x.event_id) from (
  select e.id as event_id,e.title,e.starts_at,e.series_id,s.title as series_title,left(a.summary,200) as summary,jsonb_array_length(a.highlights) as highlight_count,a.published_at
  from event_archives a join public_events e on e.id=a.event_id left join event_series s on s.id=e.series_id
  where a.published and e.is_published and e.audience<>'portal' and (p_series is null or e.series_id=p_series)
   and (q is null or position(lower(q) in lower(e.title))>0)
  order by e.starts_at desc,e.id limit p_limit offset p_offset) x),'[]');
end$$;
commit;
