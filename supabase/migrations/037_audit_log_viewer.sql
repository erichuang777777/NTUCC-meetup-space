begin;
-- F19 audit_log_viewer: admin-only, read-only unified view of existing audit tables, plus an append-only log of who viewed it.
-- Incremental: run after 013-029. Flag off => RPCs raise FEATURE_DISABLED. Turning the flag off deletes nothing.
-- Privacy: only allow-listed columns of each source are exposed. Never exposed: pii matched strings, notes, reasons, report
-- details, member_admin_events.details, emails, tokens, IPs, message bodies, email_outbox.

insert into public.feature_flags(key,label,description) values
 ('audit_log_viewer','稽核紀錄檢視','管理員唯讀檢視並匯出稽核紀錄（不顯示內容本文）')
on conflict do nothing;

create table public.audit_log_access (
 id bigint generated always as identity primary key,admin_id uuid not null,
 action text not null check(action in ('list','summary','export')),source text check(source is null or source in ('pii_override','member_admin','feature_flag','moderation','event_photo','audit_access')),
 created_at timestamptz not null default now()
);
create index audit_log_access_created on public.audit_log_access(created_at desc);
alter table public.audit_log_access enable row level security;
revoke all on public.audit_log_access from public,anon,authenticated,service_role;
revoke all on sequence public.audit_log_access_id_seq from public,anon,authenticated,service_role;
-- Belt and braces: even a role that regains privileges (or the table owner) cannot change history.
create function public.audit_log_access_immutable() returns trigger language plpgsql as $$begin raise exception 'AUDIT_LOG_APPEND_ONLY';end$$;
create trigger audit_log_access_no_change before update or delete on public.audit_log_access for each row execute function public.audit_log_access_immutable();
create trigger audit_log_access_no_truncate before truncate on public.audit_log_access for each statement execute function public.audit_log_access_immutable();

-- Shared guard: flag, admin, source allow-list, range (max 1 year). Returns [from,to].
create function public.audit_guard(p_source text,p_from timestamptz,p_to timestamptz) returns timestamptz[] language plpgsql stable security definer set search_path=public as $$declare lo timestamptz;hi timestamptz;begin
 if not is_feature_enabled('audit_log_viewer') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 if p_source is not null and p_source not in ('pii_override','member_admin','feature_flag','moderation','event_photo','audit_access') then raise exception 'INVALID_SOURCE';end if;
 hi:=coalesce(p_to,now());lo:=coalesce(p_from,hi-interval '30 days');
 if lo>hi or hi-lo>interval '1 year' then raise exception 'INVALID_RANGE';end if;
 return array[lo,hi];
end$$;

-- Internal row source with allow-listed columns only.
create function public.audit_log_rows(p_source text,p_from timestamptz,p_to timestamptz,p_actor uuid) returns table(source text,event_type text,actor_id uuid,actor_name text,subject text,occurred_at timestamptz,detail jsonb,row_id text)
language sql stable security definer set search_path=public as $$
 select u.source,u.event_type,u.actor_id,p.display_name,u.subject,u.occurred_at,u.detail,u.row_id from (
  select 'pii_override'::text source,'pii_override'::text event_type,l.user_id actor_id,l.source_channel subject,l.created_at occurred_at,
   jsonb_build_object('channel',l.source_channel,'matched_types',case when jsonb_typeof(l.matched_types)='array' then
    (select coalesce(jsonb_agg(x),'[]'::jsonb) from jsonb_array_elements_text(l.matched_types) x where x~'^[A-Za-z0-9_]{1,40}$') else '[]'::jsonb end) detail,l.id::text row_id
   from pii_override_logs l where p_source is null or p_source='pii_override'
  union all
  select 'member_admin','member_admin_'||e.event,e.actor_id,case when e.target_id is not null then 'member:'||e.target_id end,e.created_at,
   jsonb_build_object('event',e.event,'target_id',e.target_id),e.id::text
   from member_admin_events e where p_source is null or p_source='member_admin'
  union all
  select 'feature_flag',case when f.enabled then 'flag_enabled' else 'flag_disabled' end,f.actor_id,f.flag_key,f.created_at,
   jsonb_build_object('flag_key',f.flag_key,'enabled',f.enabled),f.id::text
   from feature_flag_events f where p_source is null or p_source='feature_flag'
  union all
  select 'moderation','moderation_'||m.action,m.actor_id,m.target_type||':'||m.target_id,m.created_at,
   jsonb_build_object('action',m.action,'target_type',m.target_type,'target_id',m.target_id),m.id::text
   from moderation_events m where p_source is null or p_source='moderation'
  union all
  select 'event_photo','photo_'||case when a.action~'^[a-z_]{1,40}$' then a.action else 'other' end,a.actor_id,case when a.photo_id is not null then 'photo:'||a.photo_id end,a.created_at,
   jsonb_build_object('action',case when a.action~'^[a-z_]{1,40}$' then a.action else 'other' end,'photo_id',a.photo_id),a.id::text
   from event_photo_audit a where p_source is null or p_source='event_photo'
  union all
  select 'audit_access','audit_'||c.action,c.admin_id,coalesce(c.source,'all'),c.created_at,
   jsonb_build_object('action',c.action,'source',c.source),c.id::text
   from audit_log_access c where p_source is null or p_source='audit_access'
 ) u left join profiles p on p.id=u.actor_id
 where u.occurred_at>=p_from and u.occurred_at<=p_to and (p_actor is null or u.actor_id=p_actor)
$$;

create function public.audit_log_list(p_source text default null,p_from timestamptz default null,p_to timestamptz default null,p_actor uuid default null,p_limit int default 50,p_offset int default 0)
returns jsonb language plpgsql security definer set search_path=public as $$declare g timestamptz[];r jsonb;n integer;begin
 g:=audit_guard(p_source,p_from,p_to);
 if p_limit is null or p_limit<1 or p_limit>200 then raise exception 'INVALID_LIMIT';end if;
 if p_offset is null or p_offset<0 then raise exception 'INVALID_OFFSET';end if;
 select count(*) into n from audit_log_rows(p_source,g[1],g[2],p_actor);
 select coalesce(jsonb_agg(jsonb_build_object('source',x.source,'event_type',x.event_type,'actor_id',x.actor_id,'actor_name',x.actor_name,'subject',x.subject,'occurred_at',x.occurred_at,'detail',x.detail) order by x.occurred_at desc,x.source,x.row_id desc),'[]'::jsonb) into r
  from (select * from audit_log_rows(p_source,g[1],g[2],p_actor) order by occurred_at desc,source,row_id desc limit p_limit offset p_offset) x;
 insert into audit_log_access(admin_id,action,source) values(auth.uid(),'list',p_source);
 return jsonb_build_object('total',n,'limit',p_limit,'offset',p_offset,'from',g[1],'to',g[2],'rows',r);
end$$;

create function public.audit_log_summary(p_from timestamptz default null,p_to timestamptz default null) returns jsonb language plpgsql security definer set search_path=public as $$declare g timestamptz[];r jsonb;begin
 g:=audit_guard(null,p_from,p_to);
 select jsonb_build_object('from',g[1],'to',g[2],
  'by_source',(select coalesce(jsonb_object_agg(s,c),'{}'::jsonb) from (select source s,count(*) c from audit_log_rows(null,g[1],g[2],null) group by source) a),
  'by_day',(select coalesce(jsonb_agg(jsonb_build_object('day',d,'source',s,'count',c) order by d desc,s),'[]'::jsonb) from
   (select (occurred_at at time zone 'Asia/Taipei')::date d,source s,count(*) c from audit_log_rows(null,g[1],g[2],null) group by 1,2) b)) into r;
 insert into audit_log_access(admin_id,action,source) values(auth.uid(),'summary',null);
 return r;
end$$;

create function public.audit_log_export(p_source text default null,p_from timestamptz default null,p_to timestamptz default null) returns jsonb language plpgsql security definer set search_path=public as $$declare g timestamptz[];r jsonb;n integer;begin
 g:=audit_guard(p_source,p_from,p_to);
 select count(*),coalesce(jsonb_agg(jsonb_build_object('source',x.source,'event_type',x.event_type,'actor_id',x.actor_id,'actor_name',x.actor_name,'subject',x.subject,'occurred_at',x.occurred_at,'detail',x.detail) order by x.occurred_at desc,x.source,x.row_id desc),'[]'::jsonb) into n,r
  from (select * from audit_log_rows(p_source,g[1],g[2],null) order by occurred_at desc,source,row_id desc limit 5001) x;
 insert into audit_log_access(admin_id,action,source) values(auth.uid(),'export',p_source);
 if n>5000 then r:=r-5000;end if;
 return jsonb_build_object('truncated',n>5000,'count',least(n,5000),'cap',5000,'from',g[1],'to',g[2],'rows',r);
end$$;

-- Actor lookup by display name: id + name only, max 10.
create function public.audit_log_actors(p_query text) returns jsonb language plpgsql stable security definer set search_path=public as $$declare q text;begin
 if not is_feature_enabled('audit_log_viewer') then raise exception 'FEATURE_DISABLED';end if;
 if not is_admin() then raise exception 'ADMIN_REQUIRED';end if;
 q:=trim(coalesce(p_query,''));
 if length(q)<1 or length(q)>40 then raise exception 'INVALID_QUERY';end if;
 q:=replace(replace(replace(q,'\','\\'),'%','\%'),'_','\_');
 return coalesce((select jsonb_agg(jsonb_build_object('id',id,'display_name',display_name)) from
  (select id,display_name from profiles where display_name ilike '%'||q||'%' order by display_name,id limit 10) a),'[]'::jsonb);
end$$;

revoke all on function public.audit_guard(text,timestamptz,timestamptz),public.audit_log_rows(text,timestamptz,timestamptz,uuid),public.audit_log_access_immutable() from public,anon,authenticated;
revoke all on function public.audit_log_list(text,timestamptz,timestamptz,uuid,int,int),public.audit_log_summary(timestamptz,timestamptz),public.audit_log_export(text,timestamptz,timestamptz),public.audit_log_actors(text) from public,anon,authenticated;
grant execute on function public.audit_log_list(text,timestamptz,timestamptz,uuid,int,int),public.audit_log_summary(timestamptz,timestamptz),public.audit_log_export(text,timestamptz,timestamptz),public.audit_log_actors(text) to authenticated;
commit;
