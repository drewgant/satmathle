-- Hierarchical SAT Mathle organization enrollment and least-privilege educator analytics.
create schema if not exists mathle_private;
revoke all on schema mathle_private from public, anon, authenticated;
grant usage on schema mathle_private to authenticated;

alter table public.organizations add column parent_id uuid references public.organizations(id) on delete restrict;
alter table public.organizations add constraint mathle_org_type_check check (organization_type in ('district','school','class'));
alter table public.organizations add constraint mathle_org_not_self check (id is distinct from parent_id);
alter table public.organizations alter column active set default true;
create index mathle_org_parent_idx on public.organizations(parent_id);
create index mathle_students_org_idx on public.students(organization_id);
create index mathle_results_org_idx on public.results(organization_id, completed_at);

create table public.mathle_platform_admins (
  auth_user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table public.mathle_staff (
  auth_user_id uuid not null references auth.users(id) on delete cascade,
  organization_id uuid not null references public.organizations(id) on delete restrict,
  role text not null check (role in ('district_admin','school_admin','teacher')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  primary key(auth_user_id,organization_id)
);
create index mathle_staff_organization_idx on public.mathle_staff(organization_id);
create table public.mathle_invites (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete restrict,
  code_hash text not null unique,
  invited_role text not null check (invited_role in ('student','district_admin','school_admin','teacher')),
  email text,
  max_uses integer not null check (max_uses between 1 and 5000),
  use_count integer not null default 0 check (use_count >= 0 and use_count <= max_uses),
  expires_at timestamptz not null,
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (invited_role='student' or (email is not null and max_uses=1))
);
create index mathle_invites_organization_idx on public.mathle_invites(organization_id);
alter table public.mathle_platform_admins enable row level security;
alter table public.mathle_staff enable row level security;
alter table public.mathle_invites enable row level security;
revoke all on table public.mathle_platform_admins, public.mathle_staff, public.mathle_invites, public.organizations from public, anon, authenticated;
-- No educator raw-table access: only explicit, scoped RPCs return necessary roster and reports.

create function mathle_private.is_owner() returns boolean
language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.mathle_platform_admins where auth_user_id=(select auth.uid()));
$$;

create function mathle_private.staff_role(p_org_id uuid) returns text
language sql stable security definer set search_path='' as $$
  with recursive ancestry as (
    select id,parent_id from public.organizations where id=p_org_id and active is true
    union
    select o.id,o.parent_id from public.organizations o join ancestry a on o.id=a.parent_id where o.active is true
  )
  select case when not exists(select 1 from ancestry) then null
    when mathle_private.is_owner() then 'platform_admin'
    else (select s.role from public.mathle_staff s join ancestry a on a.id=s.organization_id
      where s.auth_user_id=(select auth.uid()) and s.active
      order by case s.role when 'district_admin' then 1 when 'school_admin' then 2 else 3 end limit 1)
  end;
$$;

create function mathle_private.portal_context() returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('platform_admin',mathle_private.is_owner(),
    'organizations',coalesce((
      select jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'type',o.organization_type,'parent_id',o.parent_id,'role',r.role) order by o.organization_type,o.name)
      from public.organizations o cross join lateral (select mathle_private.staff_role(o.id) as role) r
      where o.active is true and r.role is not null
    ),'[]'::jsonb));
$$;

create function mathle_private.create_organization(p_name text,p_type text,p_parent_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  new_id uuid;
  parent_type text;
  permission text;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if p_name is null or length(trim(p_name)) not between 2 and 120 then raise exception 'Enter a name between 2 and 120 characters'; end if;
  if p_type not in ('district','school','class') or p_type is null then raise exception 'Invalid organization type'; end if;
  if p_parent_id is null then
    if not mathle_private.is_owner() or p_type='class' then raise exception 'Only the platform administrator can create a root district or school'; end if;
  else
    select organization_type into parent_type from public.organizations where id=p_parent_id and active is true;
    permission:=mathle_private.staff_role(p_parent_id);
    if permission is null or permission='teacher' then raise exception 'Not authorized to create organizations here'; end if;
    if not coalesce((p_type='school' and parent_type='district') or (p_type='class' and parent_type='school'),false) then
       raise exception 'Schools belong to districts; classes belong to schools';
    end if;
  end if;
  insert into public.organizations(name,organization_type,parent_id,active) values(trim(p_name),p_type,p_parent_id,true) returning id into new_id;
  return jsonb_build_object('id',new_id,'name',trim(p_name),'type',p_type);
end $$;

create function mathle_private.create_invite(p_organization_id uuid,p_role text,p_email text,p_max_uses integer,p_days integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  permission text:=mathle_private.staff_role(p_organization_id);
  org_type text;
  raw_code text;
  invite_id uuid;
  expiration timestamptz;
  normalized_email text:=nullif(lower(trim(p_email)),'');
begin
  if auth.uid() is null or permission is null then raise exception 'Not authorized to invite users here'; end if;
  select organization_type into org_type from public.organizations where id=p_organization_id and active is true;
  if not coalesce(p_role='student' or (permission<>'teacher' and
    ((p_role='teacher' and org_type='class') or (p_role='school_admin' and org_type='school') or (p_role='district_admin' and org_type='district'))),false)
    then raise exception 'Invalid invitation role for this organization'; end if;
  if p_role<>'student' and (normalized_email is null or normalized_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') then raise exception 'Staff invitations require the recipient email'; end if;
  if p_days is null or p_days not between 1 and 90 then raise exception 'Expiration must be 1–90 days'; end if;
  if p_role='student' and (p_max_uses is null or p_max_uses not between 1 and 5000) then raise exception 'Student invitation capacity must be 1–5000'; end if;
  raw_code:=upper(replace(gen_random_uuid()::text,'-',''));
  expiration:=now()+make_interval(days=>p_days);
  insert into public.mathle_invites(organization_id,code_hash,invited_role,email,max_uses,expires_at,created_by)
  values(p_organization_id,encode(sha256(convert_to(raw_code,'UTF8')),'hex'),p_role,normalized_email,case when p_role='student' then p_max_uses else 1 end,expiration,auth.uid())
  returning id into invite_id;
  return jsonb_build_object('id',invite_id,'code',raw_code,'expires_at',expiration,'role',p_role);
end $$;

create function mathle_private.list_invites(p_organization_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare permission text:=mathle_private.staff_role(p_organization_id);
begin
  if permission is null then raise exception 'Not authorized'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'role',i.invited_role,'email',i.email,
      'max_uses',i.max_uses,'use_count',i.use_count,'active',i.active,'expires_at',i.expires_at,'created_at',i.created_at) order by i.created_at desc)
    from public.mathle_invites i where i.organization_id=p_organization_id and (permission<>'teacher' or i.invited_role='student')),'[]'::jsonb);
end $$;

create function mathle_private.revoke_invite(p_invite_id uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare inv public.mathle_invites%rowtype; permission text;
begin
  select * into inv from public.mathle_invites where id=p_invite_id;
  permission:=mathle_private.staff_role(inv.organization_id);
  if permission is null or (permission='teacher' and inv.invited_role<>'student') then raise exception 'Not authorized'; end if;
  update public.mathle_invites set active=false where id=p_invite_id;
  return true;
end $$;

create function mathle_private.redeem_invite(p_code text,p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  account_id uuid:=auth.uid();
  account auth.users%rowtype;
  inv public.mathle_invites%rowtype;
  current_org uuid;
  account_active boolean;
  org_name text;
  org_type text;
  descendant boolean;
  already_member boolean;
begin
  if account_id is null then raise exception 'Sign in first'; end if;
  select * into account from auth.users where id=account_id and email_confirmed_at is not null;
  if not found then raise exception 'Confirm your email before joining'; end if;
  if p_kind not in ('student','staff') or p_kind is null or p_code is null or length(trim(p_code))<>32 then raise exception 'Enter a valid invitation code'; end if;
  select * into inv from public.mathle_invites
    where code_hash=encode(sha256(convert_to(upper(trim(p_code)),'UTF8')),'hex') and active and expires_at>now()
    for update;
  if not found then raise exception 'Invitation code is invalid or expired'; end if;
  if (p_kind='student' and inv.invited_role<>'student') or (p_kind='staff' and inv.invited_role='student') then raise exception 'Use the correct student or staff invitation'; end if;
  if inv.email is not null and lower(account.email) is distinct from inv.email then raise exception 'Invitation is for a different email address'; end if;
  select name,organization_type into org_name,org_type from public.organizations where id=inv.organization_id and active is true;
  if not found then raise exception 'Organization is not available'; end if;
  if p_kind='student' then
    insert into public.students(auth_user_id,first_name,last_name,email,organization_id,active,paid_access)
    values(account_id,coalesce(nullif(split_part(trim(coalesce(account.raw_user_meta_data->>'full_name','')),' ',1),''),'Student'),
      trim(regexp_replace(coalesce(account.raw_user_meta_data->>'full_name',''),'^\s*\S+','')),account.email,null,true,false)
    on conflict(auth_user_id) do nothing;
    select organization_id,active into current_org,account_active from public.students where auth_user_id=account_id for update;
    if account_active is not true then raise exception 'Student account inactive'; end if;
    if current_org=INV.organization_id then
      return jsonb_build_object('organization_id',inv.organization_id,'name',org_name,'type',org_type,'role','student','already_joined',true);
    end if;
    if current_org is not null then
      with recursive ancestors as (
        select id,parent_id from public.organizations where id=inv.organization_id and active is true
        union select o.id,o.parent_id from public.organizations o join ancestors a on o.id=a.parent_id where o.active is true
      ) select exists(select 1 from ancestors where id=current_org) into descendant;
      if not descendant then raise exception 'You already belong to another organization. Contact your administrator to transfer.'; end if;
    end if;
    if inv.use_count>=inv.max_uses then raise exception 'Invitation has reached its enrollment limit'; end if;
    update public.students set organization_id=inv.organization_id where auth_user_id=account_id;
  else
    select exists(select 1 from public.mathle_staff where auth_user_id=account_id and organization_id=inv.organization_id and role=inv.invited_role and active) into already_member;
    if already_member then return jsonb_build_object('organization_id',inv.organization_id,'name',org_name,'type',org_type,'role',inv.invited_role,'already_joined',true); end if;
    if inv.use_count>=inv.max_uses then raise exception 'Invitation has already been used'; end if;
    insert into public.mathle_staff(auth_user_id,organization_id,role,active) values(account_id,inv.organization_id,inv.invited_role,true)
    on conflict(auth_user_id,organization_id) do update set role=excluded.role,active=true;
  end if;
  update public.mathle_invites set use_count=use_count+1 where id=inv.id;
  return jsonb_build_object('organization_id',inv.organization_id,'name',org_name,'type',org_type,'role',inv.invited_role);
end $$;

create function mathle_private.student_organization() returns jsonb
language sql stable security definer set search_path='' as $$
  with recursive hierarchy as (
    select o.id,o.parent_id,o.name,o.organization_type,0 depth
    from public.students s join public.organizations o on o.id=s.organization_id
    where s.auth_user_id=(select auth.uid()) and s.active is true and o.active is true
    union all
    select o.id,o.parent_id,o.name,o.organization_type,h.depth+1
    from public.organizations o join hierarchy h on h.parent_id=o.id where o.active is true and h.depth<3
  )
  select jsonb_build_object('organization_id',(select id from hierarchy where depth=0),
     'path',coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'type',organization_type) order by depth desc) from hierarchy),'[]'::jsonb));
$$;

-- Existing own-profile and own-results RLS stays in place. Only enrollment RPCs can change org ownership.
alter policy "Students can save own results" on public.results with check (
  exists(select 1 from public.students s where s.id=results.student_id and s.auth_user_id=(select auth.uid())
    and s.active is true and s.organization_id is not distinct from results.organization_id)
  and assessment_id is null and estimated_score between 200 and 800
  and correct between 0 and 10 and incorrect between 0 and 10 and skipped between 0 and 10
  and correct+incorrect+skipped=10 and completion_time_seconds>=0
  and (assessment_details is null or (jsonb_typeof(assessment_details)='object'
    and jsonb_typeof(assessment_details->'version')='string'
    and case when jsonb_typeof(assessment_details->'responses')='array' then jsonb_array_length(assessment_details->'responses')=10 else false end
    and octet_length(assessment_details::text)<=65536))
);
create function mathle_private.staff_list(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare permission text:=mathle_private.staff_role(p_org_id);
begin
  if permission is null or permission='teacher' then raise exception 'Not authorized to manage staff'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id',s.auth_user_id,'email',u.email,'role',s.role,'active',s.active) order by u.email)
  from public.mathle_staff s join auth.users u on u.id=s.auth_user_id where s.organization_id=p_org_id),'[]'::jsonb);
end $$;

create function mathle_private.revoke_staff(p_org_id uuid,p_user_id uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare permission text:=mathle_private.staff_role(p_org_id); target_role text;
begin
  select role into target_role from public.mathle_staff where organization_id=p_org_id and auth_user_id=p_user_id;
  if permission is null or target_role is null or p_user_id=auth.uid()
    or not (permission='platform_admin' or (permission='district_admin' and target_role in ('school_admin','teacher')) or (permission='school_admin' and target_role='teacher')) then
    raise exception 'Only a higher-level administrator may revoke this staff access';
  end if;
  update public.mathle_staff set active=false where organization_id=p_org_id and auth_user_id=p_user_id;
  return true;
end $$;

create function mathle_private.educator_overview(p_org_id uuid,p_offset integer default 0,p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare answer jsonb; permission text:=mathle_private.staff_role(p_org_id);
begin
  if permission is null then raise exception 'Not authorized for this organization'; end if;
  if p_offset is null or p_offset<0 or p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid roster page'; end if;
  with recursive tree(id,name,org_type,parent_id,branch_id) as (
    select o.id,o.name,o.organization_type,o.parent_id,o.id from public.organizations o where o.id=p_org_id and o.active is true
    union all
    select o.id,o.name,o.organization_type,o.parent_id,case when t.id=p_org_id then o.id else t.branch_id end
    from public.organizations o join tree t on t.id=o.parent_id where o.active is true
  ),
  pupils as (
    select s.id,s.first_name,s.last_name,s.grade,t.name as organization,t.branch_id,s.organization_id
    from public.students s join tree t on t.id=s.organization_id where s.active is true
  ),
  attempts as (
    select r.* from public.results r join pupils s on s.id=r.student_id join tree t on t.id=r.organization_id
  ),
  latest as (
    select distinct on(student_id) student_id,estimated_score,completed_at
    from attempts order by student_id,completed_at desc nulls last,created_at desc,id desc
  ),
  first_attempt as (
    select distinct on(student_id) student_id,estimated_score
    from attempts order by student_id,completed_at asc nulls last,created_at asc,id asc
  ),
  student_stats as (
    select student_id,count(*) as attempts,round(100.0*sum(correct)/nullif(sum(correct+incorrect+skipped),0),1) as accuracy
    from attempts group by student_id
  ),
  roster as (
    select p.id,p.first_name,p.last_name,p.grade,p.organization,coalesce(st.attempts,0) as attempts,
      l.estimated_score as latest_score,f.estimated_score as first_score,st.accuracy,l.completed_at as last_completed
    from pupils p left join student_stats st on st.student_id=p.id left join latest l on l.student_id=p.id left join first_attempt f on f.student_id=p.id
    order by lower(coalesce(p.last_name,'')),lower(coalesce(p.first_name,'')),p.id offset p_offset limit p_limit
  ),
  branch_latest as (
    select distinct on(a.student_id) a.student_id,p.branch_id,a.estimated_score
    from attempts a join pupils p on p.id=a.student_id join tree t on t.id=a.organization_id and t.branch_id=p.branch_id
    order by a.student_id,a.completed_at desc nulls last,a.created_at desc,a.id desc
  ),
  branch_count as (
    select t.id,case when t.id=p_org_id then 'Direct enrollment' else t.name end name,t.org_type as type,
      count(p.id) enrolled,count(bl.student_id) tested,round(avg(bl.estimated_score),1) average_score
    from tree t left join pupils p on p.branch_id=t.id left join branch_latest bl on bl.student_id=p.id
    where t.id=p_org_id or t.parent_id=p_org_id
    group by t.id,t.name,t.org_type
  ),
  trend as (
    select (completed_at::date)::text date,round(avg(estimated_score),1) average_score,count(*) attempts
    from attempts where completed_at is not null group by completed_at::date order by completed_at::date desc limit 90
  ),
  topic_stats as (
    select coalesce(nullif(q.value->>'topic',''),'Other') topic,count(*) questions,
      count(*) filter(where q.value->>'status'='correct') correct,
      count(*) filter(where q.value->>'status'='incorrect') incorrect,
      count(*) filter(where q.value->>'status'='skipped') skipped
    from attempts a cross join lateral jsonb_array_elements(
      case when jsonb_typeof(a.assessment_details->'responses')='array' then a.assessment_details->'responses' else '[]'::jsonb end
    ) q where q.value->>'status' in ('correct','incorrect','skipped') group by 1
  ),
  skill_stats as (
    select coalesce(nullif(q.value->>'skill',''),nullif(q.value->>'topic',''),'Other') skill,count(*) questions,
      count(*) filter(where q.value->>'status'='correct') correct,
      count(*) filter(where q.value->>'status'='incorrect') incorrect,
      count(*) filter(where q.value->>'status'='skipped') skipped
    from attempts a cross join lateral jsonb_array_elements(
      case when jsonb_typeof(a.assessment_details->'responses')='array' then a.assessment_details->'responses' else '[]'::jsonb end
    ) q where q.value->>'status' in ('correct','incorrect','skipped') group by 1
  )
  select jsonb_build_object(
    'role',permission,'organization_id',p_org_id,
    'metrics',jsonb_build_object('enrolled',(select count(*) from pupils),'tested',(select count(*) from latest),
      'attempts',(select count(*) from attempts),'average_score',(select round(avg(estimated_score),1) from latest),
      'accuracy',(select round(100.0*sum(correct)/nullif(sum(correct+incorrect+skipped),0),1) from attempts),
      'avg_completion_seconds',(select round(avg(completion_time_seconds)) from attempts),
      'average_growth',(select round(avg(l.estimated_score-f.estimated_score),1) from latest l join first_attempt f using(student_id) join student_stats st using(student_id) where st.attempts>1),
      'detailed_attempts',(select count(*) from attempts where assessment_details is not null)),
    'roster',coalesce((select jsonb_agg(to_jsonb(r) order by lower(coalesce(r.last_name,'')),lower(coalesce(r.first_name,'')),r.id) from roster r),'[]'::jsonb),
    'comparisons',coalesce((select jsonb_agg(to_jsonb(b) order by b.name) from branch_count b where b.id<>p_org_id or b.enrolled>0),'[]'::jsonb),
    'trend',coalesce((select jsonb_agg(to_jsonb(t) order by t.date) from trend t),'[]'::jsonb),
    'topics',coalesce((select jsonb_agg(to_jsonb(t) order by t.correct::numeric/nullif(t.questions,0),t.topic) from topic_stats t),'[]'::jsonb),
    'skills',coalesce((select jsonb_agg(to_jsonb(s) order by s.correct::numeric/nullif(s.questions,0),s.skill) from skill_stats s),'[]'::jsonb)
  ) into answer;
  return answer;
end $$;

-- Public entry points are invoker wrappers; permission decisions live in the non-exposed schema.
revoke execute on all functions in schema mathle_private from public, anon, authenticated;
create function public.mathle_portal_context() returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.portal_context(); $$;
revoke execute on function public.mathle_portal_context() from public, anon, authenticated;
grant execute on function public.mathle_portal_context() to authenticated;
grant execute on function mathle_private.portal_context() to authenticated;
create function public.mathle_create_organization(p_name text,p_type text,p_parent_id uuid) returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.create_organization(p_name,p_type,p_parent_id); $$;
revoke execute on function public.mathle_create_organization(text,text,uuid) from public, anon, authenticated;
grant execute on function public.mathle_create_organization(text,text,uuid) to authenticated;
grant execute on function mathle_private.create_organization(text,text,uuid) to authenticated;
create function public.mathle_create_invite(p_organization_id uuid,p_role text,p_email text,p_max_uses integer,p_days integer) returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.create_invite(p_organization_id,p_role,p_email,p_max_uses,p_days); $$;
revoke execute on function public.mathle_create_invite(uuid,text,text,integer,integer) from public, anon, authenticated;
grant execute on function public.mathle_create_invite(uuid,text,text,integer,integer) to authenticated;
grant execute on function mathle_private.create_invite(uuid,text,text,integer,integer) to authenticated;
create function public.mathle_list_invites(p_organization_id uuid) returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.list_invites(p_organization_id); $$;
revoke execute on function public.mathle_list_invites(uuid) from public, anon, authenticated;
grant execute on function public.mathle_list_invites(uuid) to authenticated;
grant execute on function mathle_private.list_invites(uuid) to authenticated;
create function public.mathle_revoke_invite(p_invite_id uuid) returns boolean
language sql security invoker set search_path='' as $$ select mathle_private.revoke_invite(p_invite_id); $$;
revoke execute on function public.mathle_revoke_invite(uuid) from public, anon, authenticated;
grant execute on function public.mathle_revoke_invite(uuid) to authenticated;
grant execute on function mathle_private.revoke_invite(uuid) to authenticated;
create function public.mathle_redeem_invite(p_code text,p_kind text) returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.redeem_invite(p_code,p_kind); $$;
revoke execute on function public.mathle_redeem_invite(text,text) from public, anon, authenticated;
grant execute on function public.mathle_redeem_invite(text,text) to authenticated;
grant execute on function mathle_private.redeem_invite(text,text) to authenticated;
create function public.mathle_student_organization() returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.student_organization(); $$;
revoke execute on function public.mathle_student_organization() from public, anon, authenticated;
grant execute on function public.mathle_student_organization() to authenticated;
grant execute on function mathle_private.student_organization() to authenticated;
create function public.mathle_staff_list(p_org_id uuid) returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.staff_list(p_org_id); $$;
revoke execute on function public.mathle_staff_list(uuid) from public, anon, authenticated;
grant execute on function public.mathle_staff_list(uuid) to authenticated;
grant execute on function mathle_private.staff_list(uuid) to authenticated;
create function public.mathle_revoke_staff(p_org_id uuid,p_user_id uuid) returns boolean
language sql security invoker set search_path='' as $$ select mathle_private.revoke_staff(p_org_id,p_user_id); $$;
revoke execute on function public.mathle_revoke_staff(uuid,uuid) from public, anon, authenticated;
grant execute on function public.mathle_revoke_staff(uuid,uuid) to authenticated;
grant execute on function mathle_private.revoke_staff(uuid,uuid) to authenticated;
create function public.mathle_educator_overview(p_org_id uuid,p_offset integer,p_limit integer) returns jsonb
language sql security invoker set search_path='' as $$ select mathle_private.educator_overview(p_org_id,p_offset,p_limit); $$;
revoke execute on function public.mathle_educator_overview(uuid,integer,integer) from public, anon, authenticated;
grant execute on function public.mathle_educator_overview(uuid,integer,integer) to authenticated;
grant execute on function mathle_private.educator_overview(uuid,integer,integer) to authenticated;

notify pgrst, 'reload schema';
