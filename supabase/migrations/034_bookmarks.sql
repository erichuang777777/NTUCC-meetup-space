begin;
-- F16 bookmarks: private per-user bookmarks. Incremental, runs after 001-029.
-- Writes only through toggle_bookmark; visibility rules are exactly those of global_search (025).
-- No counts are exposed anywhere: bookmarks never feed popularity.
insert into public.feature_flags(key,label,description) values
 ('bookmarks','收藏與我的收藏','收藏展示、活動、討論、痛點與投稿，於「我的收藏」集中查看')
on conflict do nothing;

create table public.bookmarks (
 user_id uuid not null references public.profiles(id) on delete cascade,
 target_type text not null check(target_type in('space','event','thread','pain_point','talk')),
 target_id uuid not null,created_at timestamptz not null default now(),
 primary key(user_id,target_type,target_id)
);
create index bookmarks_user_created on public.bookmarks(user_id,created_at desc);
alter table public.bookmarks enable row level security;
revoke all on public.bookmarks from public,anon,authenticated;
grant select on public.bookmarks to authenticated;
create policy bookmarks_own_read on public.bookmarks for select to authenticated
 using(user_id=auth.uid() and public.is_feature_enabled('bookmarks') and public.is_verified());

-- Internal: title/snippet/link of a target iff the viewer may currently see it (global_search rules); no row otherwise.
create function public.bookmark_target_info(p_type text,p_id uuid,p_viewer uuid) returns table(title text,snippet text,link text)
language sql stable security definer set search_path=public as $$
 select s.title,left(regexp_replace(coalesce(s.body,''),'\s+',' ','g'),160),s.lk from (
  select p_type ty,x.title,x.body,x.lk from (
   select sp.title,sp.summary body,'#project/'||sp.id lk from spaces sp where p_type='space' and sp.id=p_id and sp.visibility='public' and content_visible_to('space',sp.id,p_viewer)
   union all
   select e.title,e.description,'#event/'||e.id from public_events e where p_type='event' and e.id=p_id and e.is_published and e.audience in ('public','members')
   union all
   select t.title,t.body,'#project/'||t.space_id||'/thread/'||t.id from discussion_threads t where p_type='thread' and t.id=p_id and not t.is_hidden and content_visible_to('thread',t.id,p_viewer)
   union all
   select pp.title,pp.scenario,'#pain' from pain_points pp where p_type='pain_point' and pp.id=p_id and content_visible_to('pain_point',pp.id,p_viewer)
   union all
   select tp.title,tp.abstract,'#talk_proposals' from talk_proposals tp where p_type='talk' and tp.id=p_id and is_feature_enabled('talk_proposals') and tp.status in('accepted','scheduled')
  ) x) s
$$;

create function public.toggle_bookmark(p_type text,p_id uuid) returns boolean language plpgsql security definer set search_path=public as $$
declare me uuid:=auth.uid();
begin
 if not is_feature_enabled('bookmarks') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 if p_type is null or p_type not in('space','event','thread','pain_point','talk') then raise exception 'INVALID_TARGET_TYPE';end if;
 if p_id is null then raise exception 'TARGET_NOT_FOUND';end if;
 perform pg_advisory_xact_lock(hashtext('bookmarks:'||me::text));
 -- removing is always allowed, even when the target is no longer visible
 delete from bookmarks where user_id=me and target_type=p_type and target_id=p_id;
 if found then return false;end if;
 if not exists(select 1 from bookmark_target_info(p_type,p_id,me)) then raise exception 'TARGET_NOT_FOUND';end if;
 if (select count(*) from bookmarks where user_id=me)>=500 then raise exception 'BOOKMARK_LIMIT';end if;
 insert into bookmarks(user_id,target_type,target_id) values(me,p_type,p_id);
 return true;
end$$;

create function public.my_bookmarks(p_type text default null,p_limit int default 30,p_offset int default 0)
returns table(type text,id uuid,title text,snippet text,link text,created_at timestamptz,available boolean)
language plpgsql stable security definer set search_path=public as $$
declare me uuid:=auth.uid();
begin
 if not is_feature_enabled('bookmarks') then raise exception 'FEATURE_DISABLED';end if;
 if not is_verified() then raise exception 'MEMBER_REQUIRED';end if;
 if p_type is not null and p_type not in('space','event','thread','pain_point','talk') then raise exception 'INVALID_TARGET_TYPE';end if;
 return query
 select b.target_type,b.target_id,i.title,i.snippet,i.link,b.created_at,i.link is not null
 from (select * from bookmarks k where k.user_id=me and (p_type is null or k.target_type=p_type) order by k.created_at desc,k.target_id
       limit least(greatest(coalesce(p_limit,30),1),100) offset greatest(coalesce(p_offset,0),0)) b
 left join lateral bookmark_target_info(b.target_type,b.target_id,me) i on true
 order by b.created_at desc,b.target_id;
end$$;

revoke all on function public.bookmark_target_info(text,uuid,uuid),public.toggle_bookmark(text,uuid),public.my_bookmarks(text,int,int) from public,anon,authenticated;
grant execute on function public.toggle_bookmark(text,uuid),public.my_bookmarks(text,int,int) to authenticated,service_role;
commit;
