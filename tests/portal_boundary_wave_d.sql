\set ON_ERROR_STOP on
-- Portal-only events (031/032) must stay out of every Meetup member surface added after the Portal bridge:
-- global search (substring + typo fallback + archive source), bookmarks and the archive space picker.
begin;
insert into auth.users(id,email) values
('00000000-0000-4000-8000-0000000e0001','pb-admin@example.test'),
('00000000-0000-4000-8000-0000000e0002','pb-member@example.test');
update profiles set role='admin',passcode_verified=true where id='00000000-0000-4000-8000-0000000e0001';
update profiles set passcode_verified=true where id='00000000-0000-4000-8000-0000000e0002';
update feature_flags set enabled=true where key in('global_search','event_archive','bookmarks');
insert into public_events(id,title,starts_at,ends_at,registration_opens_at,registration_closes_at,capacity,is_published,audience) values
('e5000000-0000-4000-8000-000000000001','Quillfeather portal only event',now()+interval '2 day',now()+interval '3 day',now(),now()+interval '1 day',10,true,'portal'),
('e5000000-0000-4000-8000-000000000002','Quillfeather members event',now()+interval '2 day',now()+interval '3 day',now()-interval '1 day',now()+interval '1 day',10,true,'members');
insert into event_archives(event_id,summary,published,published_at) values
('e5000000-0000-4000-8000-000000000001','quillfeather portal archive summary',true,now()),
('e5000000-0000-4000-8000-000000000002','quillfeather members archive summary',true,now());

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000e0002',true);
do $$begin
 -- positives: the members-only event and its archive are reachable
 if not exists(select 1 from global_search('quillfeather',array['event']) where id='e5000000-0000-4000-8000-000000000002') then raise exception 'members event missing';end if;
 if not exists(select 1 from global_search('quillfeather',array['archive']) where id='e5000000-0000-4000-8000-000000000002') then raise exception 'members archive missing';end if;
 -- substring path
 if exists(select 1 from global_search('quillfeather',null,50) where id='e5000000-0000-4000-8000-000000000001') then raise exception 'portal event or archive leaked into search';end if;
 -- typo fallback path (no substring hit for the misspelling)
 if exists(select 1 from global_search('quilfeather portal',null,50) where id='e5000000-0000-4000-8000-000000000001') then raise exception 'portal event leaked through typo fallback';end if;
 -- bookmarks
 begin perform toggle_bookmark('event','e5000000-0000-4000-8000-000000000001');raise exception 'portal event bookmarkable';
 exception when raise_exception then if sqlerrm<>'TARGET_NOT_FOUND' then raise;end if;end;
 if not toggle_bookmark('event','e5000000-0000-4000-8000-000000000002') then raise exception 'members event not bookmarkable';end if;
end$$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000e0001',true);
do $$begin
 begin perform event_archive_space_options('e5000000-0000-4000-8000-000000000001');raise exception 'picker accepted portal event';
 exception when raise_exception then if sqlerrm<>'EVENT_NOT_FOUND' then raise;end if;end;
 perform event_archive_space_options('e5000000-0000-4000-8000-000000000002');
end$$;
reset role;
rollback;
