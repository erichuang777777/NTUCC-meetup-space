begin;
-- M1 maintenance polish (no new flag). Incremental, runs after 001-029. Redefines global_search (025) and adds event_archive_space_options (024 UI helper).
-- 1) typo tolerance: per source, when NO row matches the substring (ILIKE) path, fall back to trigram matches
--    word_similarity(query, text) >= 0.4 (pg_trgm default word threshold is 0.6; 0.4 tolerates 1-2 wrong letters in English words of 6+ letters,
--    e.g. 'dashbord' ~ 0.78, 'dashbaord' ~ 0.55, and 1 wrong character in CJK phrases of >=5 characters; 3-character CJK words share too few trigrams and cannot be fuzzy-matched).
--    Every source is defined ONCE in CTE v (visibility predicate only); the substring and fallback paths both read from v, so visibility is identical by construction.
--    Fallback hits score below every substring hit (substring score + 2). Per-source cap of 200, min length 2 and max length 100 are unchanged.
-- 2) new source 'archive': published event archives (024), flag event_archive, members only, same visibility as event_archive_page.
create index if not exists gs_event_archives_summary_trgm on public.event_archives using gin(summary extensions.gin_trgm_ops);

-- NOTE: this replaces 032_global_search_portal_boundary's definition; any later redefinition must keep the Portal audience boundary.
create or replace function public.global_search(p_query text,p_types text[] default null,p_limit int default 20,p_offset int default 0)
returns table(type text,id uuid,title text,snippet text,link text,created_at timestamptz,score double precision)
language plpgsql stable security definer set search_path=public,extensions as $$
declare me uuid:=auth.uid();q text:=btrim(coalesce(p_query,''));pat text;lim int:=least(greatest(coalesce(p_limit,20),1),50);off int:=greatest(coalesce(p_offset,0),0);
 dir boolean;tp boolean;ar boolean;
begin
 if not is_feature_enabled('global_search') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 if length(q)<2 then raise exception 'QUERY_TOO_SHORT';end if;
 if length(q)>100 then raise exception 'QUERY_TOO_LONG';end if;
 pat:='%'||replace(replace(replace(q,'\','\\'),'%','\%'),'_','\_')||'%';
 dir:=is_feature_enabled('member_directory');tp:=is_feature_enabled('talk_proposals');ar:=is_feature_enabled('event_archive');
 return query
 with v as not materialized(
  -- columns: sk source key, ty type, title/body shown, lk link, created_at sort key, f1..f4 searched fields. Only visibility predicates here.
  -- member announcements: RLS announcements_read = any verified member
  (select 1 sk,'announcement'::text ty,a.id,a.title,a.content body,'#announcements'::text lk,a.created_at,a.title f1,a.content f2,null::text f3,null::text f4 from announcements a
   where (p_types is null or 'announcement'=any(p_types)))
  union all
  -- public editorial announcements: published only
  (select 2,'announcement',a.id,a.title,a.content,'#events',a.created_at,a.title,a.content,null,null from public_announcements a
   where a.is_published and (p_types is null or 'announcement'=any(p_types)))
  union all
  -- events: published only; verified members may see public and members audiences. Portal-only events stay out (032 boundary, kept here because this definition replaces 032's).
  (select 3,'event',e.id,e.title,btrim(e.description||' '||e.location),'#event/'||e.id,e.starts_at,e.title,e.description,e.location,null from public_events e
   where e.is_published and e.audience in ('public','members') and (p_types is null or 'event'=any(p_types)))
  union all
  -- spaces: public visibility only, not moderation-hidden for the caller (018)
  (select 4,'space',s.id,s.title,s.summary,'#project/'||s.id,s.created_at,s.title,s.summary,null,null from spaces s
   where s.visibility='public' and (p_types is null or 'space'=any(p_types)) and content_visible_to('space',s.id,me))
  union all
  -- threads: not hidden, parent space public or owned by caller, not moderation-hidden (same rule as thread_read policy + 018)
  (select 5,'thread',t.id,t.title,t.body,'#project/'||t.space_id||'/thread/'||t.id,t.created_at,t.title,t.body,null,null from discussion_threads t
   where not t.is_hidden and (p_types is null or 'thread'=any(p_types)) and content_visible_to('thread',t.id,me))
  union all
  -- replies: reply and parent thread not hidden, space rule as for threads; title is the parent thread title (not searched)
  (select 6,'reply',r.id,t.title,r.body,'#project/'||t.space_id||'/thread/'||t.id,r.created_at,r.body,null,null,null from discussion_replies r join discussion_threads t on t.id=r.thread_id
   where not r.is_hidden and not t.is_hidden and (p_types is null or 'reply'=any(p_types)) and content_visible_to('reply',r.id,me))
  union all
  -- pain points: any verified member, minus moderation-hidden
  (select 7,'pain_point',p.id,p.title,btrim(p.scenario||' '||coalesce(p.ideal_outcome,'')),'#pain',p.created_at,p.title,p.scenario,p.ideal_outcome,null from pain_points p
   where (p_types is null or 'pain_point'=any(p_types)) and content_visible_to('pain_point',p.id,me))
  union all
  -- talk proposals: only accepted/scheduled (list_accepted_talks semantics); flag talk_proposals
  (select 8,'talk',t.id,t.title,t.abstract,'#talk_proposals',coalesce(t.reviewed_at,t.created_at),t.title,t.abstract,null,null from talk_proposals t
   where tp and t.status in ('accepted','scheduled') and (p_types is null or 'talk'=any(p_types)))
  union all
  -- member directory: listed + verified + never across a contact block (search_member_directory semantics); flag member_directory
  (select 9,'member',d.user_id,p.display_name,btrim(d.bio||' '||array_to_string(d.expertise_tags,' ')||' '||d.question_topics),'#member_directory',d.updated_at,p.display_name,d.bio,d.question_topics,array_to_string(d.expertise_tags,' ') from member_directory_profiles d join profiles p on p.id=d.user_id
   where dir and d.listed and p.passcode_verified and not directory_blocked(d.user_id) and (p_types is null or 'member'=any(p_types)))
  union all
  -- published event archives (024): archive published + event published (event_archive_page rule), members only (caller is verified); flag event_archive
  (select 10,'archive',e.id,e.title||'「活動回顧」',a.summary,'#event_archive',coalesce(a.published_at,e.starts_at),e.title,a.summary,null,null from event_archives a join public_events e on e.id=a.event_id
   where ar and a.published and e.is_published and e.audience<>'portal' and (p_types is null or 'archive'=any(p_types)))
 ),
 ex as(select x.* from (select v.*,row_number() over(partition by v.sk order by v.created_at desc) rn from v
   where v.f1 ilike pat or v.f2 ilike pat or v.f3 ilike pat or v.f4 ilike pat) x where x.rn<=200),
 fz as(select x.* from (select v.*,row_number() over(partition by v.sk order by v.created_at desc) rn from v
   where not exists(select 1 from ex where ex.sk=v.sk)
    and (word_similarity(q,v.f1)>=0.4 or word_similarity(q,v.f2)>=0.4 or word_similarity(q,v.f3)>=0.4 or word_similarity(q,v.f4)>=0.4)) x where x.rn<=200),
 src as(select ex.*,true is_ex from ex union all select fz.*,false from fz)
 select s.ty,s.id,s.title,global_search_snippet(s.body,q),s.lk,s.created_at,
  (greatest(word_similarity(q,s.title),word_similarity(q,coalesce(s.body,'')))
   +case when s.title ilike pat then 1.0 else 0 end+case when coalesce(s.body,'') ilike pat then 0.5 else 0 end
   +0.3/(1+greatest(extract(epoch from now()-s.created_at),0)/86400/30)+case when s.is_ex then 2.0 else 0 end)::double precision sc
 from src s order by sc desc,s.created_at desc,s.id limit lim offset off;
end$$;

-- 3) admin space picker for the archive editor: public, non-hidden spaces; spaces of speakers of talks scheduled to the event first, then (optionally title-filtered) by recency.
create or replace function public.event_archive_space_options(p_event uuid,p_query text default null,p_limit int default 20) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare q text:=nullif(btrim(coalesce(p_query,'')),'');pat text;begin
 if not is_feature_enabled('event_archive') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 if not exists(select 1 from public_events where id=p_event and audience<>'portal') then raise exception 'EVENT_NOT_FOUND';end if;
 p_limit:=least(greatest(coalesce(p_limit,20),1),50);
 pat:='%'||replace(replace(replace(coalesce(q,''),'\','\\'),'%','\%'),'_','\_')||'%';
 return coalesce((select jsonb_agg(jsonb_build_object('id',x.id,'title',x.title,'category_tag',x.category_tag,'owner_name',x.owner_name,'speaker_match',x.sp) order by x.sp desc,x.created_at desc,x.id) from (
  select s.id,s.title,s.category_tag,p.display_name owner_name,s.created_at,
   exists(select 1 from talk_proposals tp where tp.scheduled_event_id=p_event and tp.status='scheduled' and tp.proposer_id=s.owner_id) sp
  from spaces s join profiles p on p.id=s.owner_id
  where s.visibility='public' and not content_hidden_for('space',s.id,null) and (q is null or s.title ilike pat)
  order by 6 desc,s.created_at desc,s.id limit p_limit) x),'[]');
end$$;
revoke all on function public.global_search(text,text[],int,int),public.event_archive_space_options(uuid,text,int) from public,anon,authenticated;
grant execute on function public.global_search(text,text[],int,int),public.event_archive_space_options(uuid,text,int) to authenticated,service_role;
commit;
