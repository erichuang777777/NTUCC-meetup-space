\set ON_ERROR_STOP on
begin;
insert into auth.users(id,email) values
('00000000-0000-4000-8000-0000000d0001','bm-admin@example.test'),
('00000000-0000-4000-8000-0000000d0002','bm-author@example.test'),
('00000000-0000-4000-8000-0000000d0003','bm-viewer@example.test'),
('00000000-0000-4000-8000-0000000d0004','bm-unverified@example.test'),
('00000000-0000-4000-8000-0000000d0005','bm-other@example.test');
update profiles set role='admin',passcode_verified=true where id='00000000-0000-4000-8000-0000000d0001';
update profiles set passcode_verified=true where id in('00000000-0000-4000-8000-0000000d0002','00000000-0000-4000-8000-0000000d0003','00000000-0000-4000-8000-0000000d0005');

insert into public_events(id,title,starts_at,ends_at,registration_closes_at,capacity,is_published,audience) values
('d5000000-0000-4000-8000-000000000001','Bm event',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,true,'public'),
('d5000000-0000-4000-8000-000000000002','Bm draft event',now()+interval '2 day',now()+interval '3 day',now()+interval '1 day',10,false,'public');
insert into spaces(id,owner_id,title,summary,visibility) values
('d1000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Bm public space','sum','public'),
('d1000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000d0002','Bm private space','sum','private'),
('d1000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000d0002','Bm secret title','secretbody','public');
insert into discussion_threads(id,space_id,author_id,title,body) values
('d2000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Bm thread','body'),
('d2000000-0000-4000-8000-000000000002','d1000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000d0002','Bm private thread','body');
insert into pain_points(id,proposer_id,title,scenario) values
('d4000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Bm pain','scn');
insert into talk_proposals(id,proposer_id,title,abstract,category_tag,duration_minutes,status) values
('d6000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000d0002','Bm accepted talk','abs','實戰展示',10,'accepted'),
('d6000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000d0002','Bm submitted talk','abs','實戰展示',10,'submitted');

-- flag OFF
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$begin
 begin perform toggle_bookmark('event','d5000000-0000-4000-8000-000000000001');raise exception 'toggle while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
 begin perform * from my_bookmarks();raise exception 'list while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
end$$;
reset role;
update feature_flags set enabled=true where key in('bookmarks','talk_proposals','content_reports');

-- non-verified / anon
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0004',true);
do $$begin
 begin perform toggle_bookmark('event','d5000000-0000-4000-8000-000000000001');raise exception 'unverified';exception when raise_exception then if sqlerrm<>'MEMBER_REQUIRED' then raise;end if;end;
 begin perform * from my_bookmarks();raise exception 'unverified list';exception when raise_exception then if sqlerrm<>'MEMBER_REQUIRED' then raise;end if;end;
 if (select count(*) from bookmarks)<>0 then raise exception 'unverified select';end if;
end$$;
reset role;
set local role anon;
do $$begin begin perform toggle_bookmark('event','d5000000-0000-4000-8000-000000000001');raise exception 'anon';exception when insufficient_privilege then null;end;end$$;
reset role;

-- toggle on/off, invisible rejection
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$begin
 if not toggle_bookmark('event','d5000000-0000-4000-8000-000000000001') then raise exception 'on';end if;
 if (select count(*) from my_bookmarks())<>1 then raise exception 'listed';end if;
 if toggle_bookmark('event','d5000000-0000-4000-8000-000000000001') then raise exception 'off';end if;
 if (select count(*) from my_bookmarks())<>0 then raise exception 'still listed';end if;
 begin perform toggle_bookmark('event','d5000000-0000-4000-8000-000000000002');raise exception 'draft event';exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 begin perform toggle_bookmark('space','d1000000-0000-4000-8000-000000000002');raise exception 'private space';exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 begin perform toggle_bookmark('thread','d2000000-0000-4000-8000-000000000002');raise exception 'private thread';exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 begin perform toggle_bookmark('talk','d6000000-0000-4000-8000-000000000002');raise exception 'submitted talk';exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 begin perform toggle_bookmark('pain_point',gen_random_uuid());raise exception 'missing';exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 begin perform toggle_bookmark('reply',gen_random_uuid());raise exception 'bad type';exception when raise_exception then if sqlerrm<>'INVALID_TARGET_TYPE' then raise;end if;end;
 begin perform toggle_bookmark('event',null);raise exception 'null id';exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 perform toggle_bookmark('space','d1000000-0000-4000-8000-000000000001');
 perform toggle_bookmark('space','d1000000-0000-4000-8000-000000000003');
 perform toggle_bookmark('thread','d2000000-0000-4000-8000-000000000001');
 perform toggle_bookmark('pain_point','d4000000-0000-4000-8000-000000000001');
 perform toggle_bookmark('talk','d6000000-0000-4000-8000-000000000001');
 perform toggle_bookmark('event','d5000000-0000-4000-8000-000000000001');
 if (select count(*) from my_bookmarks())<>6 then raise exception 'six';end if;
 if (select count(*) from my_bookmarks('space'))<>2 then raise exception 'type filter';end if;
 if (select count(*) from my_bookmarks(null,2,0))<>2 or (select count(*) from my_bookmarks(null,2,4))<>2 or (select count(*) from my_bookmarks(null,2,6))<>0 then raise exception 'paging';end if;
 if exists(select 1 from my_bookmarks() where not available or title is null or link is null) then raise exception 'all available';end if;
 if (select link from my_bookmarks('thread'))<>'#project/d1000000-0000-4000-8000-000000000001/thread/d2000000-0000-4000-8000-000000000001' then raise exception 'thread link';end if;
 begin perform * from my_bookmarks('reply');raise exception 'bad list type';exception when raise_exception then if sqlerrm<>'INVALID_TARGET_TYPE' then raise;end if;end;
end$$;
-- direct writes denied
do $$begin
 begin insert into bookmarks(user_id,target_type,target_id) values(auth.uid(),'event','d5000000-0000-4000-8000-000000000002');raise exception 'direct insert';exception when insufficient_privilege then null;end;
 begin delete from bookmarks;raise exception 'direct delete';exception when insufficient_privilege then null;end;
 begin update bookmarks set target_id=gen_random_uuid();raise exception 'direct update';exception when insufficient_privilege then null;end;
end$$;
reset role;

-- becomes unavailable without leaking: moderation hide, private space, unpublished event, talk withdrawn
insert into content_moderation(target_type,target_id,hidden) values('space','d1000000-0000-4000-8000-000000000003',true);
update spaces set visibility='private' where id='d1000000-0000-4000-8000-000000000001';
update public_events set is_published=false where id='d5000000-0000-4000-8000-000000000001';
update talk_proposals set status='withdrawn' where id='d6000000-0000-4000-8000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$declare n int;begin
 select count(*) into n from my_bookmarks() where not available;
 if n<>5 then raise exception 'unavailable count %',n;end if;
 if (select count(*) from my_bookmarks())<>6 then raise exception 'rows must remain listed';end if;
 if exists(select 1 from my_bookmarks() where not available and (title is not null or snippet is not null or link is not null)) then raise exception 'leak';end if;
 if not exists(select 1 from my_bookmarks() where type='pain_point' and available and title='Bm pain') then raise exception 'pain should stay available';end if;
 if exists(select 1 from my_bookmarks('thread') where available) then raise exception 'thread leak';end if;
 -- an unavailable bookmark can still be removed
 if toggle_bookmark('space','d1000000-0000-4000-8000-000000000003') then raise exception 'remove unavailable';end if;
 if (select count(*) from my_bookmarks())<>5 then raise exception 'removed';end if;
end$$;
reset role;

-- own data only
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0005',true);
do $$begin
 if (select count(*) from my_bookmarks())<>0 then raise exception 'sees others';end if;
 if (select count(*) from bookmarks)<>0 then raise exception 'table sees others';end if;
 perform toggle_bookmark('pain_point','d4000000-0000-4000-8000-000000000001');
 if (select count(*) from bookmarks)<>1 then raise exception 'own row';end if;
end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0001',true);
do $$begin if (select count(*) from bookmarks)<>0 then raise exception 'admin sees others';end if;end$$;
reset role;

-- cap 500
insert into pain_points(proposer_id,title,scenario) select '00000000-0000-4000-8000-0000000d0002','cap '||g,'s' from generate_series(1,500) g;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0002',true);
do $$declare x uuid;n int:=0;begin
 for x in select id from pain_points where title like 'cap %' order by id loop
  perform toggle_bookmark('pain_point',x);n:=n+1;
 end loop;
 if n<>500 then raise exception 'inserted %',n;end if;
 begin perform toggle_bookmark('pain_point','d4000000-0000-4000-8000-000000000001');raise exception 'over cap';exception when raise_exception then if sqlerrm<>'BOOKMARK_LIMIT' then raise;end if;end;
 if toggle_bookmark('pain_point',(select id from pain_points where title like 'cap %' limit 1)) then raise exception 'off at cap';end if;
 perform toggle_bookmark('pain_point','d4000000-0000-4000-8000-000000000001');
end$$;
reset role;

-- data survives flag off
update feature_flags set enabled=false where key='bookmarks';
do $$begin if (select count(*) from bookmarks where user_id='00000000-0000-4000-8000-0000000d0003')<>5 then raise exception 'data lost';end if;end$$;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$begin
 if (select count(*) from bookmarks)<>0 then raise exception 'readable while off';end if;
 begin perform * from my_bookmarks();raise exception 'list off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
end$$;
reset role;
update feature_flags set enabled=true where key='bookmarks';
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000d0003',true);
do $$begin if (select count(*) from my_bookmarks())<>5 then raise exception 'restored';end if;end$$;
reset role;
rollback;
