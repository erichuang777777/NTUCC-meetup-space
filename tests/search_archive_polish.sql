\set ON_ERROR_STOP on
begin;
-- M1: typo fallback in global_search, archive source, archive space picker. Users: 1 admin, 2 author/speaker, 3 viewer, 4 unverified, 5 blocked by viewer, 6 other owner
insert into auth.users(id,email) values
('00000000-0000-4000-8000-0000000d0001','sp-admin@example.test'),
('00000000-0000-4000-8000-0000000d0002','sp-author@example.test'),
('00000000-0000-4000-8000-0000000d0003','sp-viewer@example.test'),
('00000000-0000-4000-8000-0000000d0004','sp-unverified@example.test'),
('00000000-0000-4000-8000-0000000d0005','sp-blocked@example.test'),
('00000000-0000-4000-8000-0000000d0006','sp-other@example.test');
update profiles set role='admin',passcode_verified=true where id='00000000-0000-4000-8000-0000000d0001';
update profiles set passcode_verified=true,display_name='Speaker Author' where id='00000000-0000-4000-8000-0000000d0002';
update profiles set passcode_verified=true,display_name='Viewer' where id='00000000-0000-4000-8000-0000000d0003';
update profiles set passcode_verified=true,display_name='Dashboard Blocked' where id='00000000-0000-4000-8000-0000000d0005';
update profiles set passcode_verified=true,display_name='Other Owner' where id='00000000-0000-4000-8000-0000000d0006';
update feature_flags set enabled=true where key in('global_search','event_archive','talk_proposals','member_directory','content_reports');

insert into public_events(id,title,starts_at,ends_at,registration_closes_at,capacity,is_published,audience) values
('d1000000-0000-4000-8000-000000000001','dashbord typo event',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,true,'public'),
('d1000000-0000-4000-8000-000000000002','Dashboard draft event',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,false,'public'),
('d1000000-0000-4000-8000-000000000003','Quarterly Review',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,true,'public'),
('d1000000-0000-4000-8000-000000000004','Members Retro',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,true,'members'),
('d1000000-0000-4000-8000-000000000005','Hidden Event Retro',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,false,'public');
insert into public_announcements(title,content,is_published) values('Dashboard unpublished news','x',false);
insert into spaces(id,owner_id,title,summary,visibility,created_at) values
('d2000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Dashboard public space','sum','public','2030-01-05'),
('d2000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000d0002','Dashboard private space','sum','private','2030-01-04'),
('d2000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000d0002','Dashboard hidden space','sum','public','2030-01-03'),
('d2000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000d0006','活動儀表板設計分享','cjk sum','public','2030-01-02'),
('d2000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000d0006','Other public space','sum','public','2030-01-06'),
('d2000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000d0006','Gallery tools','sum','public','2030-01-01');
insert into content_moderation(target_type,target_id,hidden) values('space','d2000000-0000-4000-8000-000000000003',true);
insert into discussion_threads(id,space_id,author_id,title,body,is_hidden) values
('d3000000-0000-4000-8000-000000000001','d2000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Dashboard visible thread','b',false),
('d3000000-0000-4000-8000-000000000002','d2000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000d0002','Dashboard private thread','b',false),
('d3000000-0000-4000-8000-000000000003','d2000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Dashboard flagged thread','b',true);
insert into talk_proposals(id,proposer_id,title,abstract,category_tag,duration_minutes,status,scheduled_event_id) values
('d4000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Dashboard draft talk','abs','實戰展示',10,'draft',null),
('d4000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000d0002','Scheduled talk','abs','實戰展示',10,'scheduled','d1000000-0000-4000-8000-000000000003');
insert into member_directory_profiles(user_id,listed,bio) values
('00000000-0000-4000-8000-0000000d0002',true,'dashboard expert'),
('00000000-0000-4000-8000-0000000d0001',false,'dashboard unlisted'),
('00000000-0000-4000-8000-0000000d0005',true,'dashboard blocked');
insert into contact_blocks(owner_id,blocked_user_id) values('00000000-0000-4000-8000-0000000d0003','00000000-0000-4000-8000-0000000d0005');
-- archives: published on public event, published on members event, draft, published but event unpublished
insert into event_archives(event_id,summary,published,published_at) values
('d1000000-0000-4000-8000-000000000003','archivezeta wrap-up of the quarter',true,now()),
('d1000000-0000-4000-8000-000000000004','archivezeta members retro notes',true,now()),
('d1000000-0000-4000-8000-000000000001','archivezeta draft summary',false,null),
('d1000000-0000-4000-8000-000000000005','archivezeta hidden event summary',true,now());

-- ===== typo fallback + ranking
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$declare r record;n int;begin
 if not exists(select 1 from global_search('dashbord',array['event']) where id='d1000000-0000-4000-8000-000000000001') then raise exception 'exact event missing';end if;
 -- space source has no substring match for 'dashbord' -> fuzzy finds the public visible space only
 if not exists(select 1 from global_search('dashbord',array['space']) where id='d2000000-0000-4000-8000-000000000001') then raise exception 'typo fallback missing';end if;
 if exists(select 1 from global_search('dashbord',array['space']) where id in('d2000000-0000-4000-8000-000000000002','d2000000-0000-4000-8000-000000000003')) then raise exception 'fallback leaked private/hidden space';end if;
 select * into r from global_search('dashbord',null,50) limit 1;
 if r.id<>'d1000000-0000-4000-8000-000000000001' then raise exception 'exact not first: %',r;end if;
 if (select min(score) from global_search('dashbord',array['event']) where id='d1000000-0000-4000-8000-000000000001')<=(select max(score) from global_search('dashbord',null,50) where type<>'event') then raise exception 'exact must outrank fuzzy';end if;
 -- fallback is per source: the event source has an exact hit, so the (unpublished, similar) draft event must not appear
 if exists(select 1 from global_search('dashbord',array['event']) where id='d1000000-0000-4000-8000-000000000002') then raise exception 'draft event leaked';end if;
 if exists(select 1 from global_search('dashbord',null,50) where title in('Dashboard unpublished news','Dashboard private thread','Dashboard flagged thread','Dashboard draft talk','Dashboard draft event','Dashboard private space','Dashboard hidden space')) then raise exception 'fallback leaked hidden source';end if;
 if not exists(select 1 from global_search('dashbord',array['thread']) where id='d3000000-0000-4000-8000-000000000001') then raise exception 'visible thread fuzzy missing';end if;
 select count(*) into n from global_search('dashbord',array['member'],50);
 if n<>1 or not exists(select 1 from global_search('dashbord',array['member']) where id='00000000-0000-4000-8000-0000000d0002') then raise exception 'member fallback visibility (%)',n;end if;
 if not exists(select 1 from global_search('dashboard',array['space']) where id='d2000000-0000-4000-8000-000000000001') then raise exception 'exact dashboard';end if;
 if exists(select 1 from global_search('zzqqxx',null,50)) then raise exception 'noise matches';end if;
 -- CJK: one wrong character in a >=5-character phrase
 if not exists(select 1 from global_search('活動儀錶板設計分享',array['space']) where id='d2000000-0000-4000-8000-000000000004') then raise exception 'CJK typo fallback missing';end if;
end$$;
-- author keeps own hidden space via fallback (same visibility rule as the substring path)
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0002',true);
do $$begin
 if not exists(select 1 from global_search('dashbord',array['space'],50) where id='d2000000-0000-4000-8000-000000000003') then raise exception 'author hidden space fuzzy';end if;
 if exists(select 1 from global_search('dashbord',array['space'],50) where id='d2000000-0000-4000-8000-000000000002') then raise exception 'private space is never searchable';end if;
end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0004',true);
do $$begin begin perform * from global_search('dashbord');raise exception 'unverified';exception when raise_exception then if sqlerrm<>'MEMBER_REQUIRED' then raise;end if;end;end$$;
reset role;

-- ===== archive source
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$declare r record;begin
 select * into r from global_search('archivezeta',array['archive'],50) where id='d1000000-0000-4000-8000-000000000003';
 if r.type<>'archive' or r.title<>'Quarterly Review「活動回顧」' or r.link<>'#event_archive' or position('archivezeta' in r.snippet)=0 then raise exception 'archive row %',r;end if;
 if not exists(select 1 from global_search('archivezeta',array['archive'],50) where id='d1000000-0000-4000-8000-000000000004') then raise exception 'members-event archive hidden from member';end if;
 if (select count(*) from global_search('archivezeta',null,50) where type='archive')<>2 then raise exception 'draft/unpublished-event archive leaked';end if;
 if not exists(select 1 from global_search('archivezetta',array['archive'],50) where id='d1000000-0000-4000-8000-000000000003') then raise exception 'archive typo';end if;
 if not exists(select 1 from global_search('Quarterly',array['archive'])) then raise exception 'archive title match';end if;
end$$;
reset role;
update feature_flags set enabled=false where key='event_archive';
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$begin if exists(select 1 from global_search('archivezeta',null,50) where type='archive') then raise exception 'archive source with flag off';end if;end$$;
reset role;
update feature_flags set enabled=true where key='event_archive';

-- ===== space picker
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$begin begin perform event_archive_space_options('d1000000-0000-4000-8000-000000000003');raise exception 'member picker';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0004',true);
do $$begin begin perform event_archive_space_options('d1000000-0000-4000-8000-000000000003');raise exception 'unverified picker';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0001',true);
do $$declare j jsonb;begin
 j:=event_archive_space_options('d1000000-0000-4000-8000-000000000003');
 if j->0->>'id'<>'d2000000-0000-4000-8000-000000000001' or (j->0->>'speaker_match')::boolean is not true or j->0->>'owner_name'<>'Speaker Author' or j->0->>'category_tag' is null then raise exception 'picker first %',j->0;end if;
 if jsonb_array_length(j)<>4 then raise exception 'picker count %',jsonb_array_length(j);end if;
 if j::text like '%d2000000-0000-4000-8000-000000000002%' or j::text like '%d2000000-0000-4000-8000-000000000003%' then raise exception 'picker leaked private/hidden';end if;
 if j->1->>'id'<>'d2000000-0000-4000-8000-000000000005' then raise exception 'picker recency order %',j->1;end if;
 j:=event_archive_space_options('d1000000-0000-4000-8000-000000000003','gallery');
 if jsonb_array_length(j)<>1 or j->0->>'id'<>'d2000000-0000-4000-8000-000000000006' then raise exception 'picker query %',j;end if;
 if jsonb_array_length(event_archive_space_options('d1000000-0000-4000-8000-000000000003','%'))<>0 then raise exception 'picker wildcard';end if;
 if jsonb_array_length(event_archive_space_options('d1000000-0000-4000-8000-000000000003',null,2))<>2 then raise exception 'picker limit';end if;
 begin perform event_archive_space_options('00000000-0000-4000-8000-00000000ffff');raise exception 'no event';exception when raise_exception then if sqlerrm<>'EVENT_NOT_FOUND' then raise;end if;end;
end$$;
reset role;
update feature_flags set enabled=false where key='event_archive';
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0001',true);
do $$begin begin perform event_archive_space_options('d1000000-0000-4000-8000-000000000003');raise exception 'picker while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;end$$;
reset role;
set local role anon;
do $$begin begin perform event_archive_space_options('d1000000-0000-4000-8000-000000000003');raise exception 'anon picker';exception when insufficient_privilege then null;end;end$$;
reset role;
rollback;
