\set ON_ERROR_STOP on
begin;
-- b1 admin, b2 requester, b3 strong match, b4 weak match, b5 unlisted, b6 listed but not open, b7 blocked, b8 unverified, b9 responder
insert into auth.users(id,email) values
('00000000-0000-4000-8000-0000000000b1','hr-admin@example.test'),('00000000-0000-4000-8000-0000000000b2','hr-req@example.test'),
('00000000-0000-4000-8000-0000000000b3','hr-strong@example.test'),('00000000-0000-4000-8000-0000000000b4','hr-weak@example.test'),
('00000000-0000-4000-8000-0000000000b5','hr-unlisted@example.test'),('00000000-0000-4000-8000-0000000000b6','hr-closed@example.test'),
('00000000-0000-4000-8000-0000000000b7','hr-blocked@example.test'),('00000000-0000-4000-8000-0000000000b8','hr-unverified@example.test'),
('00000000-0000-4000-8000-0000000000b9','hr-responder@example.test');
update profiles set role='admin',passcode_verified=true,display_name='Admin A' where id='00000000-0000-4000-8000-0000000000b1';
update profiles set passcode_verified=true,display_name='Requester R' where id='00000000-0000-4000-8000-0000000000b2';
update profiles set passcode_verified=true,display_name='Strong S' where id='00000000-0000-4000-8000-0000000000b3';
update profiles set passcode_verified=true,display_name='Weak W' where id='00000000-0000-4000-8000-0000000000b4';
update profiles set passcode_verified=true,display_name='Unlisted U' where id='00000000-0000-4000-8000-0000000000b5';
update profiles set passcode_verified=true,display_name='Closed C' where id='00000000-0000-4000-8000-0000000000b6';
update profiles set passcode_verified=true,display_name='Blocked B' where id='00000000-0000-4000-8000-0000000000b7';
update profiles set passcode_verified=true,display_name='Responder P' where id='00000000-0000-4000-8000-0000000000b9';
insert into member_directory_profiles(user_id,listed,open_to_questions,expertise_tags) values
('00000000-0000-4000-8000-0000000000b3',true,true,'{Python,SQL}'),
('00000000-0000-4000-8000-0000000000b4',true,true,'{python,Excel}'),
('00000000-0000-4000-8000-0000000000b5',false,true,'{Python,SQL}'),
('00000000-0000-4000-8000-0000000000b6',true,false,'{Python,SQL}'),
('00000000-0000-4000-8000-0000000000b7',true,true,'{Python,SQL}'),
('00000000-0000-4000-8000-0000000000b8',true,true,'{Python,SQL}'),
('00000000-0000-4000-8000-0000000000b9',true,true,'{Rust}');
insert into contact_blocks(owner_id,blocked_user_id) values('00000000-0000-4000-8000-0000000000b7','00000000-0000-4000-8000-0000000000b2');
create function public.t_expect(p_sql text,p_err text) returns void language plpgsql as $$begin
 begin execute p_sql;exception when others then if sqlerrm=p_err or (p_err='DENIED' and sqlstate='42501') then return;end if;raise exception 'Expected % but got % (%)',p_err,sqlerrm,p_sql;end;
 raise exception 'Expected % but statement succeeded (%)',p_err,p_sql;
end$$;
grant execute on function public.t_expect(text,text) to anon,authenticated,service_role;
create temp table ids(name text primary key,id uuid);
grant all on ids to authenticated,service_role;

-- flag OFF: everything denied
set local role service_role;
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t','b','{Python}',false)$q$,'FEATURE_DISABLED');
select t_expect($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b2',gen_random_uuid(),'x')$q$,'FEATURE_DISABLED');
reset role;set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
select t_expect($q$select * from list_help_requests()$q$,'FEATURE_DISABLED');
select t_expect($q$select get_help_request(gen_random_uuid())$q$,'FEATURE_DISABLED');
reset role;
update feature_flags set enabled=true where key in('help_requests','member_directory','notifications','content_reports');

-- privileges
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
select t_expect($q$select create_help_request(auth.uid(),'t','b','{Python}',false)$q$,'DENIED');
select t_expect($q$select respond_to_help_request(auth.uid(),gen_random_uuid(),'x')$q$,'DENIED');
select t_expect($q$select close_help_request(auth.uid(),gen_random_uuid())$q$,'DENIED');
select t_expect($q$insert into help_requests(requester_id,title,body,tags) values(auth.uid(),'t','b','{a}')$q$,'DENIED');
select t_expect($q$insert into help_responses(request_id,responder_id,body) values(gen_random_uuid(),auth.uid(),'x')$q$,'DENIED');
select t_expect($q$select count(*) from help_responses$q$,'DENIED');
select t_expect($q$select count(*) from help_request_notified$q$,'DENIED');
select t_expect($q$select help_request_visible(gen_random_uuid(),auth.uid())$q$,'DENIED');
reset role;set local role anon;
select t_expect($q$select count(*) from help_requests$q$,'DENIED');
select t_expect($q$select * from list_help_requests()$q$,'DENIED');
reset role;set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b8',true);
select t_expect($q$select * from list_help_requests()$q$,'MEMBER_REQUIRED');
select t_expect($q$select get_help_request(gen_random_uuid())$q$,'MEMBER_REQUIRED');

-- validation (service_role)
reset role;set local role service_role;
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b8','t','b','{Python}',false)$q$,'MEMBER_REQUIRED');
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','','b','{Python}',false)$q$,'INVALID_REQUEST');
select t_expect(format($q$select create_help_request('00000000-0000-4000-8000-0000000000b2',%L,'b','{Python}',false)$q$,repeat('字',121)),'INVALID_REQUEST');
select t_expect(format($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t',%L,'{Python}',false)$q$,repeat('字',2001)),'INVALID_REQUEST');
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t','b','{}',false)$q$,'INVALID_TAGS');
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t','b','{a,b,c,d,e,f}',false)$q$,'INVALID_TAGS');
select t_expect(format($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t','b',array[%L],false)$q$,repeat('x',21)),'INVALID_TAGS');
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t','身分證 A123456789','{Python}',false)$q$,'PII_DETECTED');
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','t','b','{A123456789}',false)$q$,'PII_DETECTED');
do $$begin if exists(select 1 from help_requests) then raise exception 'invalid requests were stored';end if;end$$;
-- the service-only skip flag (a logged force_override) bypasses the DB check
select create_help_request('00000000-0000-4000-8000-0000000000b9','override','病歷號 12345678','{Rust}',false,true);
reset role;
delete from help_requests;delete from notifications;

-- create with matching: strong(2 tags) and weak; unlisted/not-open/blocked/unverified/requester/responder excluded
set local role service_role;
insert into ids select 'a',(create_help_request('00000000-0000-4000-8000-0000000000b2','  如何用 Python 串 API  ','想自動化匯出報表，卡在登入驗證，有人可以指點嗎？',array[' python ','Python','SQL','sql server'],true)->>'id')::uuid;
reset role;
do $$declare r help_requests;begin
 select * into r from help_requests where id=(select id from ids where name='a');
 if r.title<>'如何用 Python 串 API' or lower(r.tags::text)<>'{python,sql,"sql server"}' then raise exception 'normalization: % %',r.title,r.tags;end if;
 if not r.anonymous or r.status<>'open' then raise exception 'defaults wrong';end if;
 if (select count(*) from help_request_notified where request_id=r.id)<>2 then raise exception 'expected 2 matched users, got %',(select count(*) from help_request_notified where request_id=r.id);end if;
 if not exists(select 1 from help_request_notified where user_id='00000000-0000-4000-8000-0000000000b3' and request_id=r.id)
  or not exists(select 1 from help_request_notified where user_id='00000000-0000-4000-8000-0000000000b4' and request_id=r.id) then raise exception 'wrong matched set';end if;
 if exists(select 1 from notifications where type='help_request_match' and user_id in('00000000-0000-4000-8000-0000000000b2','00000000-0000-4000-8000-0000000000b5','00000000-0000-4000-8000-0000000000b6','00000000-0000-4000-8000-0000000000b7','00000000-0000-4000-8000-0000000000b8','00000000-0000-4000-8000-0000000000b9')) then raise exception 'notified an ineligible user';end if;
 if exists(select 1 from notifications where type='help_request_match' and (title<>'有人需要您的專長' or link<>'#help_requests' or body like '%API%' or body like '%報表%' or body like '%Requester%' or body<>'標籤：'||array_to_string(r.tags,'、'))) then raise exception 'notification leaks content: %',(select body from notifications where type='help_request_match' limit 1);end if;
 if exists(select 1 from notifications where type='help_request_match' and payload::text like '%0000000000b2%') then raise exception 'payload leaks requester';end if;
 if (select count(*) from notifications where type='help_request_match')<>2 then raise exception 'wrong notification count';end if;
end$$;

-- directory flag off: no matching notifications
update feature_flags set enabled=false where key='member_directory';
set local role service_role;
insert into ids select 'nodir',(create_help_request('00000000-0000-4000-8000-0000000000b2','x','y','{Python}',false)->>'id')::uuid;
reset role;
do $$begin if (select count(*) from notifications where type='help_request_match')<>2 then raise exception 'matched while directory off';end if;end$$;
update feature_flags set enabled=true where key='member_directory';
delete from help_requests where id=(select id from ids where name='nodir');

-- cap of 20 recipients; recently notified members rank last
insert into auth.users(id,email) select ('10000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'hr-bulk'||i||'@example.test' from generate_series(1,25) i;
update profiles set passcode_verified=true,display_name='Bulk' where id::text like '10000000-0000-4000-8000-%';
insert into member_directory_profiles(user_id,listed,open_to_questions,expertise_tags)
 select ('10000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,true,true,'{Kubernetes}' from generate_series(1,25) i;
insert into notifications(user_id,type,title,created_at) select ('10000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'help_request_match','old',now()-interval '1 day' from generate_series(1,5) i;
set local role service_role;
insert into ids select 'k',(create_help_request('00000000-0000-4000-8000-0000000000b2','k8s help','how to?','{Kubernetes}',false)->>'id')::uuid;
reset role;
do $$begin
 if (select count(*) from help_request_notified where request_id=(select id from ids where name='k'))<>20 then raise exception 'cap of 20 not applied';end if;
 if exists(select 1 from help_request_notified where request_id=(select id from ids where name='k') and user_id::text between '10000000-0000-4000-8000-000000000001' and '10000000-0000-4000-8000-000000000005') then raise exception 'recently notified users must rank last';end if;
 if exists(select 1 from notifications n where n.type='help_request_match' and n.payload ? 'request_id' group by n.user_id,n.payload->>'request_id' having count(*)>1) then raise exception 'duplicate notification for one request';end if;
end$$;
delete from help_requests where id=(select id from ids where name='k');
delete from notifications where user_id::text like '10000000-0000-4000-8000-%';
delete from member_directory_profiles where user_id::text like '10000000-0000-4000-8000-%';

-- visibility & anonymity
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b9',true);
do $$declare l record;j jsonb;n int;begin
 select * into l from list_help_requests() where id=(select id from ids where name='a');
 if l.id is null then raise exception 'member cannot list open request';end if;
 if l.requester_name is not null or l.is_mine then raise exception 'anonymous requester leaked: %',l.requester_name;end if;
 if (select to_jsonb(x)::text from list_help_requests() x where id=l.id) like '%0000000000b2%' then raise exception 'requester id in listing';end if;
 j:=get_help_request(l.id);
 if j::text like '%0000000000b2%' or j::text like '%Requester%' or j->>'requester_name' is not null then raise exception 'detail leaks requester: %',j;end if;
 select count(*) into n from help_requests;if n<>0 then raise exception 'member reads help_requests directly';end if;
end$$;
-- requester: sees own name, may read own rows but never the requester_id column
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
do $$declare l record;begin
 select * into l from list_help_requests() where id=(select id from ids where name='a');
 if not l.is_mine or l.requester_name<>'Requester R' then raise exception 'requester should see own identity';end if;
 if (select count(*) from help_requests)<>1 then raise exception 'requester should read own row';end if;
end$$;
select t_expect($q$select requester_id from help_requests$q$,'DENIED');
select t_expect($q$select * from help_requests$q$,'DENIED');
-- admin: row-level access but no requester_id and no identity in listings
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b1',true);
do $$declare l record;begin
 if (select count(*) from help_requests)<>1 then raise exception 'admin direct select count';end if;
 select * into l from list_help_requests() where id=(select id from ids where name='a');
 if l.requester_name is not null or l.is_mine then raise exception 'admin sees anonymous requester';end if;
 if (get_help_request(l.id))::text like '%0000000000b2%' then raise exception 'admin detail leaks requester id';end if;
end$$;
select t_expect($q$select requester_id from help_requests$q$,'DENIED');

-- non-anonymous request exposes the display name; filters
reset role;set local role service_role;
insert into ids select 'named',(create_help_request('00000000-0000-4000-8000-0000000000b2','公開求助','Excel 樞紐分析','{Excel}',false)->>'id')::uuid;
reset role;set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b9',true);
do $$begin
 if (select requester_name from list_help_requests() where id=(select id from ids where name='named'))<>'Requester R' then raise exception 'named requester should be shown';end if;
 if (select count(*) from list_help_requests('open','excel'))<>1 then raise exception 'tag filter (case-insensitive)';end if;
 if (select count(*) from list_help_requests(null,null,'樞紐'))<>1 then raise exception 'text search';end if;
 if (select count(*) from list_help_requests(null,null,'100%'))<>0 then raise exception 'like escape';end if;
 if (select count(*) from list_help_requests('resolved'))<>0 then raise exception 'status filter';end if;
 if (select count(*) from list_help_requests('mine'))<>0 then raise exception 'mine filter';end if;
end$$;
select t_expect($q$select * from list_help_requests('bogus')$q$,'INVALID_STATUS');

-- responses
reset role;set local role service_role;
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b8',%L,'hi')$q$,(select id from ids where name='a')),'MEMBER_REQUIRED');
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b2',%L,'hi')$q$,(select id from ids where name='a')),'CANNOT_RESPOND_OWN');
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b7',%L,'hi')$q$,(select id from ids where name='a')),'BLOCKED');
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b9',%L,'')$q$,(select id from ids where name='a')),'INVALID_RESPONSE');
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b9',%L,'A123456789')$q$,(select id from ids where name='a')),'PII_DETECTED');
select t_expect($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b9',gen_random_uuid(),'hi')$q$,'REQUEST_NOT_FOUND');
insert into ids select 'r1',(respond_to_help_request('00000000-0000-4000-8000-0000000000b3',(select id from ids where name='a'),'先看 OAuth 流程')->>'id')::uuid;
insert into ids select 'r2',(respond_to_help_request('00000000-0000-4000-8000-0000000000b9',(select id from ids where name='a'),'可以用 service account')->>'id')::uuid;
reset role;
do $$begin
 if (select count(*) from notifications where type='help_response' and user_id='00000000-0000-4000-8000-0000000000b2')<>2 then raise exception 'requester should get a notification per response';end if;
 if exists(select 1 from notifications where type='help_response' and (body not in('Strong S','Responder P') or title<>'您的求助有新回覆')) then raise exception 'help_response body must be the responder name only';end if;
end$$;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b4',true);
do $$declare j jsonb;begin
 j:=get_help_request((select id from ids where name='a'));
 -- Both rows are inserted in one transaction, so created_at ties: compare the set of names, not their order.
 if jsonb_array_length(j->'responses')<>2 or (select array_agg(r->>'responder_name' order by r->>'responder_name') from jsonb_array_elements(j->'responses') r)<>array['Responder P','Strong S'] then raise exception 'responses missing/with names: %',j;end if;
 if (select response_count from list_help_requests() where id=(select id from ids where name='a'))<>2 then raise exception 'response_count';end if;
end$$;

-- per-request cap (50) and per-user daily cap (20), via direct inserts as superuser
reset role;
insert into auth.users(id,email) select ('20000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'hr-fill'||i||'@example.test' from generate_series(1,48) i;
update profiles set passcode_verified=true where id::text like '20000000-0000-4000-8000-%';
insert into help_responses(request_id,responder_id,body) select (select id from ids where name='a'),('20000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'fill' from generate_series(1,48) i;
set local role service_role;
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b5',%L,'one too many')$q$,(select id from ids where name='a')),'RESPONSE_LIMIT');
reset role;
delete from help_responses where body='fill';
insert into help_requests(requester_id,title,body,tags)
 select '00000000-0000-4000-8000-0000000000b2','bulk '||i,'x','{Misc}' from generate_series(1,21) i;
insert into help_responses(request_id,responder_id,body) select id,'00000000-0000-4000-8000-0000000000b5','spam' from(select id from help_requests where title like 'bulk %' order by title limit 20) q;
insert into ids select 'bulk21',(select id from help_requests where title like 'bulk %' and not exists(select 1 from help_responses where request_id=help_requests.id));
set local role service_role;
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b5',%L,'21st today')$q$,(select id from ids where name='bulk21')),'RATE_LIMITED');
-- requester already created >=10 requests today
select t_expect($q$select create_help_request('00000000-0000-4000-8000-0000000000b2','one more','x','{Misc}',false)$q$,'RATE_LIMITED');
reset role;
delete from help_requests where title like 'bulk %';

-- resolve / close / update (requester only, one helpful response)
set local role service_role;
select t_expect(format($q$select resolve_help_request('00000000-0000-4000-8000-0000000000b9',%L,null,null)$q$,(select id from ids where name='a')),'REQUEST_NOT_FOUND');
select t_expect(format($q$select resolve_help_request('00000000-0000-4000-8000-0000000000b2',%L,%L,null)$q$,(select id from ids where name='a'),(select gen_random_uuid())),'RESPONSE_NOT_FOUND');
select t_expect(format($q$select resolve_help_request('00000000-0000-4000-8000-0000000000b2',%L,null,%L)$q$,(select id from ids where name='a'),repeat('字',501)),'INVALID_NOTE');
select t_expect(format($q$select resolve_help_request('00000000-0000-4000-8000-0000000000b2',%L,null,'A123456789')$q$,(select id from ids where name='a')),'PII_DETECTED');
select resolve_help_request('00000000-0000-4000-8000-0000000000b2',(select id from ids where name='a'),(select id from ids where name='r2'),'用 service account 解決了');
select t_expect(format($q$select resolve_help_request('00000000-0000-4000-8000-0000000000b2',%L,null,null)$q$,(select id from ids where name='a')),'NOT_OPEN');
select t_expect(format($q$select respond_to_help_request('00000000-0000-4000-8000-0000000000b9',%L,'late')$q$,(select id from ids where name='a')),'NOT_OPEN');
select t_expect(format($q$select update_help_request('00000000-0000-4000-8000-0000000000b2',%L,'t','b','{Python}')$q$,(select id from ids where name='a')),'NOT_OPEN');
select t_expect(format($q$select update_help_request('00000000-0000-4000-8000-0000000000b9',%L,'t','b','{Python}')$q$,(select id from ids where name='named')),'REQUEST_NOT_FOUND');
select update_help_request('00000000-0000-4000-8000-0000000000b2',(select id from ids where name='named'),'公開求助（改）','Excel 樞紐分析與圖表',array['Excel','圖表']);
select t_expect(format($q$select close_help_request('00000000-0000-4000-8000-0000000000b9',%L)$q$,(select id from ids where name='named')),'REQUEST_NOT_FOUND');
select close_help_request('00000000-0000-4000-8000-0000000000b2',(select id from ids where name='named'));
reset role;set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b4',true);
do $$declare j jsonb;begin
 j:=get_help_request((select id from ids where name='a'));
 if j->>'status'<>'resolved' or (j->>'helpful_response_id')::uuid<>(select id from ids where name='r2') or not (select (x->>'is_helpful')::boolean from jsonb_array_elements(j->'responses') x where x->>'id'=(select id::text from ids where name='r2')) then raise exception 'resolve state wrong: %',j;end if;
 if (select count(*) from list_help_requests('resolved'))<>1 then raise exception 'resolved should stay visible';end if;
 if exists(select 1 from list_help_requests() where id=(select id from ids where name='named')) then raise exception 'closed listed to others';end if;
end$$;
select t_expect(format($q$select get_help_request(%L)$q$,(select id from ids where name='named')),'REQUEST_NOT_FOUND');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
do $$begin if (select count(*) from list_help_requests('closed'))<>1 or (select count(*) from list_help_requests('mine'))<>2 then raise exception 'requester closed/mine lists';end if;end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b1',true);
do $$begin if (select count(*) from list_help_requests('closed'))<>1 then raise exception 'admin closed list';end if;end$$;

-- moderation: reports allowed; hidden request invisible to others, visible to requester/admin
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b4',true);
select report_content('help_request',(select id from ids where name='a'),'spam','looks off');
select report_content('help_response',(select id from ids where name='r1'),'spam',null);
select t_expect(format($q$select report_content('help_request',%L,'spam',null)$q$,(select id from ids where name='named')),'TARGET_NOT_FOUND');
select t_expect($q$select report_content('bogus',gen_random_uuid(),'spam',null)$q$,'INVALID_TARGET_TYPE');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
select t_expect(format($q$select report_content('help_request',%L,'spam',null)$q$,(select id from ids where name='a')),'CANNOT_REPORT_OWN');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b1',true);
do $$declare q jsonb;p jsonb;begin
 q:=admin_report_queue('open');
 select x.preview into p from jsonb_to_recordset(q) as x(target_type text,preview jsonb) where x.target_type='help_request';
 if p->>'author_name'<>'匿名同仁' or p->>'author_id' is not null then raise exception 'admin report preview reveals anonymous requester: %',p;end if;
 if q::text like '%0000000000b2%' then raise exception 'report queue leaks requester id';end if;
end$$;
select moderate_content('help_request',(select id from ids where name='a'),true,'違規');
select moderate_content('help_response',(select id from ids where name='r1'),true,null);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b4',true);
do $$begin if exists(select 1 from list_help_requests() where id=(select id from ids where name='a')) then raise exception 'hidden request still listed';end if;end$$;
select t_expect(format($q$select get_help_request(%L)$q$,(select id from ids where name='a')),'REQUEST_NOT_FOUND');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
do $$declare l record;begin
 select * into l from list_help_requests('mine') where id=(select id from ids where name='a');
 if l.id is null or not l.hidden then raise exception 'requester should still see hidden request flagged';end if;
 if (select count(*) from help_requests where id=(select id from ids where name='a'))<>1 then raise exception 'requester direct read of hidden';end if;
end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b1',true);
do $$begin if not exists(select 1 from list_help_requests() where id=(select id from ids where name='a')) then raise exception 'admin should see hidden request';end if;end$$;
select moderate_content('help_request',(select id from ids where name='a'),false,null);
-- hidden response alone is dropped from the detail for others
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b4',true);
do $$begin if jsonb_array_length(get_help_request((select id from ids where name='a'))->'responses')<>1 then raise exception 'hidden response still shown';end if;end$$;

-- flag OFF again: everything denied, data kept
reset role;
update feature_flags set enabled=false where key='help_requests';
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000b2',true);
select t_expect($q$select * from list_help_requests()$q$,'FEATURE_DISABLED');
do $$begin if exists(select 1 from help_requests) then raise exception 'rows visible while off';end if;end$$;
reset role;
do $$begin if (select count(*) from help_requests)<2 then raise exception 'data deleted';end if;end$$;
rollback;
