\set ON_ERROR_STOP on
begin;
insert into auth.users(id,email) values
('00000000-0000-4000-8000-0000000000f1','cf-alice@example.test'),
('00000000-0000-4000-8000-0000000000f2','cf-bob@example.test'),
('00000000-0000-4000-8000-0000000000f3','cf-unverified@example.test');
update profiles set passcode_verified=true where id in('00000000-0000-4000-8000-0000000000f1','00000000-0000-4000-8000-0000000000f2');
insert into public_events(id,title,location,starts_at,ends_at,registration_closes_at,capacity,is_published,status) values
('f1700000-0000-4000-8000-000000000001','CF 活動 A','A 室',now()+interval '5 days',now()+interval '5 days 1 hour',now()+interval '4 days',10,true,'scheduled'),
('f1700000-0000-4000-8000-000000000002','CF 活動 B 候補','B 室',now()+interval '6 days',now()+interval '6 days 1 hour',now()+interval '5 days',10,true,'scheduled'),
('f1700000-0000-4000-8000-000000000003','CF 活動 C 已取消活動','C 室',now()-interval '2 days',now()-interval '2 days'+interval '1 hour',now()-interval '3 days',10,true,'scheduled'),
('f1700000-0000-4000-8000-000000000004','CF 活動 D 取消報名','D 室',now()+interval '7 days',now()+interval '7 days 1 hour',now()+interval '6 days',10,true,'scheduled'),
('f1700000-0000-4000-8000-000000000005','CF 活動 E 未發布','E 室',now()+interval '8 days',now()+interval '8 days 1 hour',now()+interval '7 days',10,false,'scheduled'),
('f1700000-0000-4000-8000-000000000006','CF 活動 F Bob 專屬','F 室',now()+interval '9 days',now()+interval '9 days 1 hour',now()+interval '8 days',10,true,'scheduled'),
('f1700000-0000-4000-8000-000000000007','CF 活動 G 太舊的取消','G 室',now()-interval '60 days',now()-interval '60 days'+interval '1 hour',now()-interval '61 days',10,true,'scheduled');
insert into event_registrations(event_id,user_id,status,eligibility_status,waitlisted_at) values
('f1700000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000000f1','registered','approved',null),
('f1700000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000000f1','waitlisted','approved',now()),
('f1700000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000000f1','registered','approved',null),
('f1700000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000000f1','cancelled','approved',null),
('f1700000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000000f1','registered','approved',null),
('f1700000-0000-4000-8000-000000000007','00000000-0000-4000-8000-0000000000f1','cancelled','approved',null),
('f1700000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000000f2','registered','approved',null);
update public_events set status='cancelled' where id='f1700000-0000-4000-8000-000000000003';

create function pg_temp.expect(q text,code text) returns void language plpgsql as $$begin
 begin execute q;raise exception 'NOT DENIED: %',q;exception when raise_exception then if sqlerrm<>code then raise;end if;end;end$$;
grant execute on function pg_temp.expect(text,text) to authenticated,service_role;

-- flag OFF: everything denied
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000f1',true);
select pg_temp.expect('select my_calendar_feed_status()','FEATURE_DISABLED');
reset role;
select pg_temp.expect($q$select set_calendar_feed_token('00000000-0000-4000-8000-0000000000f1','ntucc_cal_aaaa',repeat('a',64))$q$,'FEATURE_DISABLED');
select pg_temp.expect($q$select resolve_calendar_feed_token(repeat('a',64))$q$,'FEATURE_DISABLED');
select pg_temp.expect($q$select * from calendar_feed_events('00000000-0000-4000-8000-0000000000f1')$q$,'FEATURE_DISABLED');
update feature_flags set enabled=true where key='calendar_feed';

-- authenticated cannot read table or call service RPCs
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000f1',true);
do $$begin
 begin perform count(*) from calendar_feed_tokens;raise exception 'Direct select';exception when insufficient_privilege then null;end;
 begin insert into calendar_feed_tokens(user_id,token_prefix,token_hash) values(auth.uid(),'x',repeat('b',64));raise exception 'Direct insert';exception when insufficient_privilege then null;end;
 begin perform set_calendar_feed_token(auth.uid(),'ntucc_cal_aaaa',repeat('a',64));raise exception 'rpc';exception when insufficient_privilege then null;end;
 begin perform * from calendar_feed_events(auth.uid());raise exception 'rpc';exception when insufficient_privilege then null;end;
 begin perform resolve_calendar_feed_token(repeat('a',64));raise exception 'rpc';exception when insufficient_privilege then null;end;
end$$;
-- status when no token
do $$begin if (my_calendar_feed_status()->>'active')::boolean then raise exception 'active without token';end if;end$$;
reset role;
-- non-verified denied
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000f3',true);
select pg_temp.expect('select my_calendar_feed_status()','MEMBER_REQUIRED');
reset role;
select pg_temp.expect($q$select set_calendar_feed_token('00000000-0000-4000-8000-0000000000f3','ntucc_cal_aaaa',repeat('a',64))$q$,'MEMBER_REQUIRED');
select pg_temp.expect($q$select set_calendar_feed_token('00000000-0000-4000-8000-0000000000f1','ntucc_cal_aaaa','plaintext-not-a-hash')$q$,'INVALID_TOKEN');

-- create (service role): hash only
set local role service_role;
select set_calendar_feed_token('00000000-0000-4000-8000-0000000000f1','ntucc_cal_aaaa',repeat('a',64));
select set_calendar_feed_token('00000000-0000-4000-8000-0000000000f2','ntucc_cal_bbbb',repeat('b',64));
reset role;
do $$begin
 if(select count(*) from calendar_feed_tokens)<>2 then raise exception 'one token per user expected';end if;
 if exists(select 1 from calendar_feed_tokens where token_hash like 'ntucc_cal_%' or token_hash !~ '^[a-f0-9]{64}$') then raise exception 'non-hash stored';end if;
end$$;

-- rotation: one row per user, old hash invalid, new hash valid, last_used reset
set local role service_role;
do $$declare u uuid;begin
 u:=resolve_calendar_feed_token(repeat('a',64));
 if u is distinct from '00000000-0000-4000-8000-0000000000f1' then raise exception 'resolve failed';end if;
 if(select last_used_at from calendar_feed_tokens where user_id=u) is null then raise exception 'last_used not set';end if;
 perform set_calendar_feed_token(u,'ntucc_cal_cccc',repeat('c',64));
 if resolve_calendar_feed_token(repeat('a',64)) is not null then raise exception 'old hash still valid';end if;
 if resolve_calendar_feed_token(repeat('c',64)) is distinct from u then raise exception 'new hash invalid';end if;
 if(select count(*) from calendar_feed_tokens where user_id=u)<>1 then raise exception 'more than one token';end if;
 if resolve_calendar_feed_token(repeat('9',64)) is not null then raise exception 'unknown hash resolved';end if;
end$$;
reset role;

-- last_used_at touched at most once per hour
do $$declare t1 timestamptz;t2 timestamptz;begin
 select last_used_at into t1 from calendar_feed_tokens where user_id='00000000-0000-4000-8000-0000000000f1';
 perform pg_sleep(0.05);
 perform resolve_calendar_feed_token(repeat('c',64));
 select last_used_at into t2 from calendar_feed_tokens where user_id='00000000-0000-4000-8000-0000000000f1';
 if t1<>t2 then raise exception 'last_used_at updated twice within an hour';end if;
 update calendar_feed_tokens set last_used_at=now()-interval '2 hours' where user_id='00000000-0000-4000-8000-0000000000f1';
 perform resolve_calendar_feed_token(repeat('c',64));
 if(select last_used_at from calendar_feed_tokens where user_id='00000000-0000-4000-8000-0000000000f1')<now()-interval '1 minute' then raise exception 'last_used_at not refreshed';end if;
end$$;

-- own status via RPC: prefix only, no hash
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000f1',true);
do $$declare s jsonb:=my_calendar_feed_status();begin
 if not (s->>'active')::boolean or s->>'token_prefix'<>'ntucc_cal_cccc' then raise exception 'bad status %',s;end if;
 if s::text like '%'||repeat('c',64)||'%' or s ? 'token_hash' then raise exception 'hash leaked';end if;
end$$;
reset role;

-- own-data-only feed rows
do $$declare n int;begin
 select count(*) into n from calendar_feed_events('00000000-0000-4000-8000-0000000000f1');
 if n<>4 then raise exception 'alice expected 4 rows got %',n;end if;
 if exists(select 1 from calendar_feed_events('00000000-0000-4000-8000-0000000000f1') where event_id in('f1700000-0000-4000-8000-000000000005','f1700000-0000-4000-8000-000000000006','f1700000-0000-4000-8000-000000000007')) then
  raise exception 'unpublished / other user / too-old cancelled leaked';end if;
 if(select state from calendar_feed_events('00000000-0000-4000-8000-0000000000f1') where event_id='f1700000-0000-4000-8000-000000000001')<>'registered' then raise exception 'A';end if;
 if(select state from calendar_feed_events('00000000-0000-4000-8000-0000000000f1') where event_id='f1700000-0000-4000-8000-000000000002')<>'waitlisted' then raise exception 'B';end if;
 if(select state from calendar_feed_events('00000000-0000-4000-8000-0000000000f1') where event_id='f1700000-0000-4000-8000-000000000003')<>'cancelled' then raise exception 'C cancelled event';end if;
 if(select state from calendar_feed_events('00000000-0000-4000-8000-0000000000f1') where event_id='f1700000-0000-4000-8000-000000000004')<>'cancelled' then raise exception 'D cancelled registration';end if;
 select count(*) into n from calendar_feed_events('00000000-0000-4000-8000-0000000000f2');
 if n<>1 then raise exception 'bob expected 1 row got %',n;end if;
 if exists(select 1 from calendar_feed_events('00000000-0000-4000-8000-0000000000f2') where event_id<>'f1700000-0000-4000-8000-000000000006') then raise exception 'bob leak';end if;
end$$;

-- revoke
set local role service_role;
do $$begin
 if not revoke_calendar_feed_token('00000000-0000-4000-8000-0000000000f1') then raise exception 'revoke returned false';end if;
 if resolve_calendar_feed_token(repeat('c',64)) is not null then raise exception 'revoked token resolves';end if;
 if revoke_calendar_feed_token('00000000-0000-4000-8000-0000000000f1') then raise exception 'second revoke returned true';end if;
end$$;
reset role;

-- a member who is no longer verified stops resolving; re-enabling the flag keeps data (flag off never deletes)
update profiles set passcode_verified=false where id='00000000-0000-4000-8000-0000000000f2';
do $$begin if resolve_calendar_feed_token(repeat('b',64)) is not null then raise exception 'unverified resolves';end if;end$$;
update profiles set passcode_verified=true where id='00000000-0000-4000-8000-0000000000f2';
update feature_flags set enabled=false where key='calendar_feed';
select pg_temp.expect($q$select resolve_calendar_feed_token(repeat('b',64))$q$,'FEATURE_DISABLED');
do $$begin if(select count(*) from calendar_feed_tokens)<>1 then raise exception 'flag off deleted data';end if;end$$;
update feature_flags set enabled=true where key='calendar_feed';
do $$begin if resolve_calendar_feed_token(repeat('b',64)) is null then raise exception 'not working after re-enable';end if;end$$;

-- deleting the profile removes the token
delete from auth.users where id='00000000-0000-4000-8000-0000000000f2';
do $$begin if exists(select 1 from calendar_feed_tokens) then raise exception 'cascade failed';end if;end$$;
rollback;
