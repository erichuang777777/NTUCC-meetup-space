\set ON_ERROR_STOP on
begin;
insert into auth.users(id,email) values
('00000000-0000-4000-8000-0000000019a1','al-admin@example.test'),
('00000000-0000-4000-8000-0000000019a2','al-admin2@example.test'),
('00000000-0000-4000-8000-0000000019a3','al-member@example.test'),
('00000000-0000-4000-8000-0000000019a4','al-unverified@example.test');
update profiles set role='admin',passcode_verified=true,display_name='Audit Alice' where id='00000000-0000-4000-8000-0000000019a1';
update profiles set role='admin',passcode_verified=true,display_name='Audit Bob' where id='00000000-0000-4000-8000-0000000019a2';
update profiles set passcode_verified=true,display_name='Member Carol' where id='00000000-0000-4000-8000-0000000019a3';

-- Seed all sources with fixed times (2026-03-10 12:00 Taipei = 04:00Z; and 23:30 Taipei on 03-10 = 15:30Z; 00:30 Taipei 03-11 = 16:30Z on 03-10).
insert into pii_override_logs(user_id,source_channel,matched_types,created_at) values
('00000000-0000-4000-8000-0000000019a3','web_ui','["email","SECRETMATCHEDVALUE-a@b.test"]','2026-03-10 04:00:00+00'),
('00000000-0000-4000-8000-0000000019a3','rest_api','["phone"]','2026-03-10 15:30:00+00');
insert into member_admin_events(actor_id,target_id,event,details,created_at) values
('00000000-0000-4000-8000-0000000019a1','00000000-0000-4000-8000-0000000019a3','role_changed','{"email":"LEAKEMAIL@secret.test","note":"SECRETDETAILS"}','2026-03-10 04:00:00+00');
insert into feature_flag_events(flag_key,enabled,actor_id,created_at) values
('polls',true,'00000000-0000-4000-8000-0000000019a1','2026-03-10 04:00:00+00'),
('polls',false,'00000000-0000-4000-8000-0000000019a2','2026-03-10 16:30:00+00');
insert into moderation_events(target_type,target_id,action,actor_id,note,created_at) values
('thread','b0000000-0000-4000-8000-000000000001','hide','00000000-0000-4000-8000-0000000019a2','SECRETMODNOTE harassment details','2026-03-10 04:00:00+00');
insert into event_photo_audit(photo_id,actor_id,action,reason,created_at) values
(null,'00000000-0000-4000-8000-0000000019a1','publish','SECRETPHOTOREASON','2026-03-10 04:00:00+00');
insert into feature_flags(key,label) values('al_dummy','x') on conflict do nothing;

-- flag off
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a1',true);
do $$begin
 begin perform audit_log_list();raise exception 'list while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
 begin perform audit_log_summary();raise exception 'summary while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
 begin perform audit_log_export();raise exception 'export while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
 begin perform audit_log_actors('a');raise exception 'actors while off';exception when raise_exception then if sqlerrm<>'FEATURE_DISABLED' then raise;end if;end;
end$$;
reset role;
update feature_flags set enabled=true where key='audit_log_viewer';

-- non-admins
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a3',true);
do $$begin
 begin perform audit_log_list();raise exception 'member list';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;
 begin perform audit_log_summary();raise exception 'member summary';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;
 begin perform audit_log_export();raise exception 'member export';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;
 begin perform audit_log_actors('a');raise exception 'member actors';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;
 begin perform 1 from audit_log_access;raise exception 'member read table';exception when insufficient_privilege then null;end;
 begin perform audit_log_rows(null,now()-interval '1 day',now(),null);raise exception 'member internal rows';exception when insufficient_privilege then null;end;
end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a4',true);
do $$begin
 begin perform audit_log_list();raise exception 'unverified list';exception when raise_exception then if sqlerrm<>'ADMIN_REQUIRED' then raise;end if;end;
end$$;
reset role;set local role anon;
do $$begin
 begin perform audit_log_list();raise exception 'anon list';exception when insufficient_privilege then null;end;
 begin perform audit_log_export();raise exception 'anon export';exception when insufficient_privilege then null;end;
end$$;
reset role;
do $$begin if exists(select 1 from audit_log_access) then raise exception 'denied calls were logged';end if;end$$;

-- admin
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a1',true);
do $$declare r jsonb;s text:='2026-03-01 00:00:00+00';e text:='2026-03-31 00:00:00+00';begin
 -- validation
 begin perform audit_log_list('bogus');raise exception 'bad source';exception when raise_exception then if sqlerrm<>'INVALID_SOURCE' then raise;end if;end;
 begin perform audit_log_list('pii_override_logs;--');raise exception 'bad source 2';exception when raise_exception then if sqlerrm<>'INVALID_SOURCE' then raise;end if;end;
 begin perform audit_log_list(null,'2025-01-01','2026-03-01');raise exception '>1y';exception when raise_exception then if sqlerrm<>'INVALID_RANGE' then raise;end if;end;
 begin perform audit_log_list(null,'2026-03-02','2026-03-01');raise exception 'from>to';exception when raise_exception then if sqlerrm<>'INVALID_RANGE' then raise;end if;end;
 begin perform audit_log_summary('2024-01-01','2026-03-01');raise exception 'summary >1y';exception when raise_exception then if sqlerrm<>'INVALID_RANGE' then raise;end if;end;
 begin perform audit_log_export(null,'2024-01-01','2026-03-01');raise exception 'export >1y';exception when raise_exception then if sqlerrm<>'INVALID_RANGE' then raise;end if;end;
 begin perform audit_log_list(null,s::timestamptz,e::timestamptz,null,201);raise exception 'limit 201';exception when raise_exception then if sqlerrm<>'INVALID_LIMIT' then raise;end if;end;
 begin perform audit_log_list(null,s::timestamptz,e::timestamptz,null,0);raise exception 'limit 0';exception when raise_exception then if sqlerrm<>'INVALID_LIMIT' then raise;end if;end;
 begin perform audit_log_list(null,s::timestamptz,e::timestamptz,null,10,-1);raise exception 'offset -1';exception when raise_exception then if sqlerrm<>'INVALID_OFFSET' then raise;end if;end;
 begin perform audit_log_actors('');raise exception 'empty query';exception when raise_exception then if sqlerrm<>'INVALID_QUERY' then raise;end if;end;

 -- list: all 7 seeded + sorted newest first
 r:=audit_log_list(null,s::timestamptz,e::timestamptz,null,50,0);
 if (r->>'total')::int<>7 or jsonb_array_length(r->'rows')<>7 then raise exception 'Expected 7 rows: %',r->>'total';end if;
 if (r->'rows'->0->>'occurred_at')::timestamptz<>'2026-03-10 16:30:00+00' then raise exception 'Not newest first';end if;
 if (r->'rows'->0->>'actor_name')<>'Audit Bob' or r->'rows'->0->>'event_type'<>'flag_disabled' then raise exception 'Bad first row %',r->'rows'->0;end if;
 -- filters
 if (audit_log_list('pii_override',s::timestamptz,e::timestamptz)->>'total')::int<>2 then raise exception 'source filter';end if;
 if (audit_log_list(null,s::timestamptz,e::timestamptz,'00000000-0000-4000-8000-0000000019a2')->>'total')::int<>2 then raise exception 'actor filter';end if;
 r:=audit_log_list(null,s::timestamptz,e::timestamptz,null,2,2);
 if jsonb_array_length(r->'rows')<>2 or (r->>'total')::int<>7 then raise exception 'pagination';end if;
 -- pii matched_types keeps type names only
 r:=audit_log_list('pii_override',s::timestamptz,e::timestamptz);
 if r->'rows'->1->'detail'->'matched_types'<>'["email"]'::jsonb then raise exception 'matched_types %',r->'rows'->1->'detail';end if;
 -- allow-listed keys only
 if exists(select 1 from jsonb_array_elements(audit_log_list(null,s::timestamptz,e::timestamptz)->'rows') x where (select array_agg(k order by k) from jsonb_object_keys(x) k)<>array['actor_id','actor_name','detail','event_type','occurred_at','source','subject']) then raise exception 'Unexpected row columns';end if;

end$$;
-- privacy: serialize every RPC output and search for seeded sensitive strings
create temp table al_out(t text);
grant all on al_out to authenticated;
insert into al_out select audit_log_list(null,'2026-03-01','2026-03-31',null,200)::text;
insert into al_out select audit_log_export(null,'2026-03-01','2026-03-31')::text;
insert into al_out select audit_log_summary('2026-03-01','2026-03-31')::text;
insert into al_out select audit_log_actors('Audit')::text;
insert into al_out select audit_log_list()::text;
do $$declare s text;bad text;begin
 select string_agg(t,' ') into s from al_out;
 foreach bad in array array['SECRETMATCHEDVALUE','a@b.test','LEAKEMAIL','secret.test','SECRETDETAILS','SECRETMODNOTE','harassment','SECRETPHOTOREASON','example.test','token','password'] loop
  if position(lower(bad) in lower(s))>0 then raise exception 'Sensitive string leaked: %',bad;end if;
 end loop;
end$$;

-- summary counts (Asia/Taipei buckets): 03-10 Taipei has 04:00Z x5 events + 15:30Z... recompute explicitly
do $$declare r jsonb;begin
 r:=audit_log_summary('2026-03-01','2026-03-31');
 if (r->'by_source'->>'pii_override')::int<>2 or (r->'by_source'->>'member_admin')::int<>1 or (r->'by_source'->>'feature_flag')::int<>2
  or (r->'by_source'->>'moderation')::int<>1 or (r->'by_source'->>'event_photo')::int<>1 then raise exception 'by_source %',r->'by_source';end if;
 -- 2026-03-10 04:00Z..15:59Z => Taipei 03-10; 16:30Z => Taipei 03-11 (feature flag disabled)
 if (select sum((x->>'count')::int) from jsonb_array_elements(r->'by_day') x where x->>'day'='2026-03-10')<>6 then raise exception 'day 03-10 %',r->'by_day';end if;
 if (select sum((x->>'count')::int) from jsonb_array_elements(r->'by_day') x where x->>'day'='2026-03-11')<>1 then raise exception 'day 03-11 %',r->'by_day';end if;
 if r::text like '%Audit Alice%' or r::text like '%actor%' then raise exception 'summary has names';end if;
end$$;

-- access logging (admin a1 so far: list x?, summary, export, plus calls above)
reset role;
do $$begin
 if not exists(select 1 from audit_log_access where action='list') or not exists(select 1 from audit_log_access where action='summary' and source is null)
  or not exists(select 1 from audit_log_access where action='export') then raise exception 'Access not logged';end if;
 if exists(select 1 from audit_log_access where admin_id<>'00000000-0000-4000-8000-0000000019a1') then raise exception 'Wrong admin logged';end if;
 -- actor lookup is not an access-log action
 if (select count(*) from audit_log_access where action not in ('list','summary','export'))<>0 then raise exception 'bad action';end if;
end$$;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a2',true);
do $$declare r jsonb;n integer;begin
 -- another admin sees admin 1's access, with source filter
 r:=audit_log_list('audit_access',now()-interval '1 day',now()+interval '1 day');
 if (r->>'total')::int<4 then raise exception 'Admin2 cannot see access log %',r->>'total';end if;
 if not exists(select 1 from jsonb_array_elements(r->'rows') x where x->>'actor_name'='Audit Alice' and x->>'event_type'='audit_export') then raise exception 'Export access not visible';end if;
 if not exists(select 1 from jsonb_array_elements(r->'rows') x where x->>'event_type'='audit_summary' and x->'detail'->'source'='null'::jsonb) then raise exception 'Summary access detail';end if;
 -- own access is logged with the source
 perform audit_log_export('moderation',now()-interval '1 day',now()+interval '1 day');
end$$;
reset role;
do $$begin
 if not exists(select 1 from audit_log_access where admin_id='00000000-0000-4000-8000-0000000019a2' and action='export' and source='moderation') then raise exception 'Admin2 export not logged';end if;
end$$;

-- append-only
do $$begin
 begin update audit_log_access set action='list';raise exception 'update allowed';exception when raise_exception then if sqlerrm<>'AUDIT_LOG_APPEND_ONLY' then raise;end if;end;
 begin delete from audit_log_access;raise exception 'delete allowed';exception when raise_exception then if sqlerrm<>'AUDIT_LOG_APPEND_ONLY' then raise;end if;end;
 begin truncate audit_log_access;raise exception 'truncate allowed';exception when raise_exception then if sqlerrm<>'AUDIT_LOG_APPEND_ONLY' then raise;end if;end;
 if has_table_privilege('authenticated','public.audit_log_access','INSERT,UPDATE,DELETE,SELECT') or has_table_privilege('service_role','public.audit_log_access','INSERT') or has_table_privilege('service_role','public.audit_log_access','UPDATE') or has_table_privilege('service_role','public.audit_log_access','DELETE') or has_table_privilege('anon','public.audit_log_access','SELECT') then raise exception 'Privilege leak';end if;
end$$;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a1',true);
do $$begin
 begin delete from audit_log_access;raise exception 'admin delete';exception when insufficient_privilege then null;end;
 begin insert into audit_log_access(admin_id,action) values(auth.uid(),'list');raise exception 'admin insert';exception when insufficient_privilege then null;end;
end$$;

-- actors lookup: id+name only, max 10, wildcards escaped
do $$declare r jsonb;begin
 r:=audit_log_actors('audit');
 if jsonb_array_length(r)<>2 or (select array_agg(k order by k) from jsonb_object_keys(r->0) k)<>array['display_name','id'] then raise exception 'actors %',r;end if;
 if jsonb_array_length(audit_log_actors('%'))<>0 then raise exception 'wildcard not escaped';end if;
end$$;
reset role;
insert into auth.users(id,email) select ('00000000-0000-4000-8000-00000019b'||lpad(i::text,3,'0'))::uuid,'al-bulk'||i||'@example.test' from generate_series(1,12) i;
update profiles set display_name='Bulkname '||right(id::text,3) where email like 'al-bulk%';
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a1',true);
do $$begin if jsonb_array_length(audit_log_actors('bulkname'))<>10 then raise exception 'actors cap';end if;end$$;

-- export cap 5000
reset role;
insert into pii_override_logs(user_id,source_channel,matched_types,created_at)
select '00000000-0000-4000-8000-0000000019a3','web_ui','["email"]','2026-06-01 00:00:00+00'::timestamptz+i*interval '1 second' from generate_series(1,5100) i;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000019a1',true);
do $$declare r jsonb;begin
 r:=audit_log_export('pii_override','2026-05-01','2026-07-01');
 if not (r->>'truncated')::boolean or (r->>'count')::int<>5000 or jsonb_array_length(r->'rows')<>5000 then raise exception 'export cap %',r->>'count';end if;
 r:=audit_log_export('pii_override','2026-03-01','2026-03-31');
 if (r->>'truncated')::boolean or jsonb_array_length(r->'rows')<>2 then raise exception 'small export';end if;
end$$;
rollback;
