-- Approval-based pilot, school/district license management, and safe purchase requests.
create table public.mathle_organization_licenses (
 organization_id uuid primary key references public.organizations(id) on delete restrict,
 kind text not null check(kind in ('pilot','annual','complimentary')),
 status text not null default 'active' check(status in ('active','suspended')),
 valid_until timestamptz,
 updated_at timestamptz not null default now(),
 updated_by uuid references auth.users(id) on delete set null,
 payment_order_id uuid,
 check(kind='complimentary' or valid_until is not null)
);
alter table public.mathle_organization_licenses enable row level security;
revoke all on public.mathle_organization_licenses from public,anon,authenticated;
insert into public.mathle_organization_licenses(organization_id,kind) select id,'complimentary' from public.organizations where parent_id is null on conflict do nothing;

create table public.mathle_access_requests (
 id uuid primary key default gen_random_uuid(),
 requester_id uuid not null references auth.users(id) on delete restrict,
 contact_name text not null,
 contact_email text not null,
 organization_name text not null,
 requested_role text not null check(requested_role in ('teacher','school_admin','district_admin')),
 request_kind text not null check(request_kind in ('pilot','invoice','district_quote','nonprofit')),
 class_name text,
 notes text,
 status text not null default 'pending' check(status in ('pending','approved','declined')),
 organization_id uuid references public.organizations(id) on delete restrict,
 created_at timestamptz not null default now(),
 decided_at timestamptz,
 decided_by uuid references auth.users(id) on delete set null
);
create index mathle_requests_user_idx on public.mathle_access_requests(requester_id,created_at desc);
create index mathle_requests_status_idx on public.mathle_access_requests(status,created_at desc);
create unique index mathle_request_pending_unique on public.mathle_access_requests(requester_id,lower(organization_name),request_kind,requested_role) where status='pending';
alter table public.mathle_access_requests enable row level security;
revoke all on public.mathle_access_requests from public,anon,authenticated;

create function mathle_private.initialize_license() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.parent_id is null then insert into public.mathle_organization_licenses(organization_id,kind) values(new.id,'complimentary'); end if;
 return new;
end $$;
revoke execute on function mathle_private.initialize_license() from public,anon,authenticated;
create trigger mathle_initialize_license after insert on public.organizations for each row execute function mathle_private.initialize_license();

create function mathle_private.license_info(p_org_id uuid) returns jsonb language sql stable security definer set search_path='' as $$
 with recursive ancestry as (
 select id,parent_id,active from public.organizations where id=p_org_id
 union all select o.id,o.parent_id,o.active from public.organizations o join ancestry a on o.id=a.parent_id
 )
 select coalesce((select jsonb_build_object('root_id',l.organization_id,'kind',l.kind,'valid_until',l.valid_until,'status',
 case when l.status='suspended' or exists(select 1 from ancestry where active is not true) then 'suspended'
 when l.valid_until is not null and l.valid_until<=now() then 'expired' else 'active' end)
 from ancestry a join public.mathle_organization_licenses l on l.organization_id=a.id where a.parent_id is null),'{"status":"unavailable"}'::jsonb);
$$;
revoke execute on function mathle_private.license_info(uuid) from public,anon,authenticated;
create function mathle_private.organization_has_access(p_org_id uuid) returns boolean language sql stable security definer set search_path='' as $$
 select mathle_private.license_info(p_org_id)->>'status'='active';
$$;
revoke execute on function mathle_private.organization_has_access(uuid) from public,anon,authenticated;
grant execute on function mathle_private.organization_has_access(uuid) to authenticated;

create function mathle_private.get_license(p_org_id uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or mathle_private.staff_role(p_org_id) is null then raise exception 'Not authorized'; end if;
 return mathle_private.license_info(p_org_id);
end $$;
create function mathle_private.submit_access_request(p_role text,p_kind text,p_name text,p_organization text,p_class text,p_notes text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u auth.users%rowtype; rid uuid;
begin
 select * into u from auth.users where id=auth.uid() and email_confirmed_at is not null;
 if not found then raise exception 'Verify your email and sign in before submitting a request'; end if;
 if p_role is null or p_role not in ('teacher','school_admin','district_admin') or p_kind is null or p_kind not in ('pilot','invoice','district_quote','nonprofit') then raise exception 'Invalid request type'; end if;
 if (p_role='teacher' and p_kind not in ('pilot','nonprofit')) or (p_kind='district_quote' and p_role<>'district_admin') or (p_kind='invoice' and p_role<>'school_admin') then raise exception 'Choose a valid request for your account type'; end if;
 if length(trim(coalesce(p_name,''))) not between 2 and 120 or length(trim(coalesce(p_organization,''))) not between 2 and 120 then raise exception 'Enter your contact and organization names'; end if;
 if p_role='teacher' and length(trim(coalesce(p_class,''))) not between 2 and 120 then raise exception 'Enter your class name'; end if;
 if length(coalesce(p_notes,''))>1000 then raise exception 'Notes must be at most 1000 characters'; end if;
 perform pg_advisory_xact_lock(hashtextextended(u.id::text,0));
 if (select count(*) from public.mathle_access_requests where requester_id=u.id and status='pending')>=5 then raise exception 'You have five pending requests. Wait for review.'; end if;
 insert into public.mathle_access_requests(requester_id,contact_email,contact_name,organization_name,requested_role,request_kind,class_name,notes)
 values(u.id,u.email,trim(p_name),trim(p_organization),p_role,p_kind,nullif(trim(p_class),''),nullif(trim(p_notes),''))
 returning id into rid;
 return jsonb_build_object('id',rid,'status','pending');
exception when unique_violation then raise exception 'You already have a pending request for this organization';
end $$;
create function mathle_private.access_requests() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(r) order by case when r.status='pending' then 0 else 1 end,r.created_at desc),'[]'::jsonb) from
 (select id,contact_name,contact_email,organization_name,requested_role,request_kind,class_name,notes,status,organization_id,created_at,decided_at
 from public.mathle_access_requests where requester_id=auth.uid() or mathle_private.is_owner()
 order by case when status='pending' then 0 else 1 end,created_at desc limit 250) r;
$$;
create function mathle_private.decide_access_request(p_request_id uuid,p_decision text) returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.mathle_access_requests%rowtype; root uuid; target uuid; k text; exp timestamptz; typ text;
begin
 if not mathle_private.is_owner() then raise exception 'Only the platform administrator can approve requests'; end if;
 select * into r from public.mathle_access_requests where id=p_request_id for update;
 if not found or r.status<>'pending' then raise exception 'Request is no longer pending'; end if;
 if p_decision='decline' then
 update public.mathle_access_requests set status='declined',decided_at=now(),decided_by=auth.uid() where id=r.id;
 return jsonb_build_object('status','declined'); end if;
 if p_decision='pilot' and r.request_kind='pilot' then k:='pilot'; exp:=now()+interval '30 days';
 elsif p_decision='complimentary' and r.request_kind='nonprofit' then k:='complimentary'; exp:=null;
 elsif p_decision='annual' and r.request_kind in ('invoice','district_quote') and r.requested_role<>'teacher' then k:='annual'; exp:=now()+interval '1 year';
 else raise exception 'Approval must match the request type'; end if;
 if not exists(select 1 from auth.users where id=r.requester_id and email_confirmed_at is not null and lower(email)=lower(r.contact_email)) then raise exception 'The requester account email has changed; request a new submission'; end if;
 typ:=case when r.requested_role='district_admin' then 'district' else 'school' end;
 insert into public.organizations(name,organization_type,parent_id,active) values(r.organization_name,typ,null,true) returning id into root;
 update public.mathle_organization_licenses set kind=k,valid_until=exp,updated_by=auth.uid(),updated_at=now() where organization_id=root;
 target:=root;
 if r.requested_role='teacher' then
 insert into public.organizations(name,organization_type,parent_id,active) values(r.class_name,'class',root,true) returning id into target;
 end if;
 insert into public.mathle_staff(auth_user_id,organization_id,role,active) values(r.requester_id,target,r.requested_role,true);
 update public.mathle_access_requests set status='approved',organization_id=target,decided_at=now(),decided_by=auth.uid() where id=r.id;
 return jsonb_build_object('status','approved','organization_id',target,'root_id',root,'kind',k,'valid_until',exp);
end $$;
create function mathle_private.manage_license(p_org_id uuid,p_action text) returns jsonb language plpgsql security definer set search_path='' as $$
declare root uuid; l public.mathle_organization_licenses%rowtype;
begin
 if not mathle_private.is_owner() then raise exception 'Only the platform administrator can change a license'; end if;
 root:=(mathle_private.license_info(p_org_id)->>'root_id')::uuid;
 select * into l from public.mathle_organization_licenses where organization_id=root for update;
 if not found then raise exception 'License not found'; end if;
 if p_action='suspend' then update public.mathle_organization_licenses set status='suspended',updated_at=now(),updated_by=auth.uid() where organization_id=root;
 elsif p_action='restore' then update public.mathle_organization_licenses set status='active',updated_at=now(),updated_by=auth.uid() where organization_id=root;
 elsif p_action='annual' then update public.mathle_organization_licenses set kind='annual',status='active',valid_until=(case when kind='annual' and valid_until>now() then valid_until else now() end)+interval '1 year',updated_at=now(),updated_by=auth.uid(),payment_order_id=null where organization_id=root;
 elsif p_action='complimentary' then update public.mathle_organization_licenses set kind='complimentary',status='active',valid_until=null,updated_at=now(),updated_by=auth.uid(),payment_order_id=null where organization_id=root;
 else raise exception 'Invalid action'; end if;
 return mathle_private.license_info(p_org_id);
end $$;
create or replace function mathle_private.create_organization(p_name text,p_type text,p_parent_id uuid)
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
    if not mathle_private.organization_has_access(p_parent_id) then raise exception 'Organization license is inactive or expired'; end if;
    if permission is null or permission='teacher' then raise exception 'Not authorized to create organizations here'; end if;
    if not coalesce((p_type='school' and parent_type='district') or (p_type='class' and parent_type='school'),false) then
       raise exception 'Schools belong to districts; classes belong to schools';
    end if;
  end if;
  insert into public.organizations(name,organization_type,parent_id,active) values(trim(p_name),p_type,p_parent_id,true) returning id into new_id;
  return jsonb_build_object('id',new_id,'name',trim(p_name),'type',p_type);
end $$;
create or replace function mathle_private.create_invite(p_organization_id uuid,p_role text,p_email text,p_max_uses integer,p_days integer)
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
  if not mathle_private.organization_has_access(p_organization_id) then raise exception 'Organization license is inactive or expired'; end if;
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
create or replace function mathle_private.redeem_invite(p_code text,p_kind text) returns jsonb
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
  if not mathle_private.organization_has_access(inv.organization_id) then raise exception 'Organization license is inactive or expired'; end if;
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
create or replace function mathle_private.student_organization() returns jsonb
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
     'license',mathle_private.license_info((select id from hierarchy where depth=0)), 'path',coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'type',organization_type) order by depth desc) from hierarchy),'[]'::jsonb));
$$;
alter policy "Students can save own results" on public.results with check (
  exists(select 1 from public.students s where s.id=results.student_id and s.auth_user_id=(select auth.uid())
    and s.active is true and s.organization_id is not distinct from results.organization_id)
  and (organization_id is null or mathle_private.organization_has_access(organization_id))
  and assessment_id is null and estimated_score between 200 and 800
  and correct between 0 and 10 and incorrect between 0 and 10 and skipped between 0 and 10
  and correct+incorrect+skipped=10 and completion_time_seconds>=0
  and (assessment_details is null or (jsonb_typeof(assessment_details)='object'
    and jsonb_typeof(assessment_details->'version')='string'
    and case when jsonb_typeof(assessment_details->'responses')='array' then jsonb_array_length(assessment_details->'responses')=10 else false end
    and octet_length(assessment_details::text)<=65536))
);
revoke execute on function mathle_private.get_license(uuid) from public,anon,authenticated;
grant execute on function mathle_private.get_license(uuid) to authenticated;
create function public.mathle_get_license(p_org_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.get_license(p_org_id); $$;
revoke execute on function public.mathle_get_license(uuid) from public,anon,authenticated;
grant execute on function public.mathle_get_license(uuid) to authenticated;
revoke execute on function mathle_private.submit_access_request(text,text,text,text,text,text) from public,anon,authenticated;
grant execute on function mathle_private.submit_access_request(text,text,text,text,text,text) to authenticated;
create function public.mathle_submit_access_request(p_role text,p_kind text,p_name text,p_organization text,p_class text,p_notes text) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.submit_access_request(p_role,p_kind,p_name,p_organization,p_class,p_notes); $$;
revoke execute on function public.mathle_submit_access_request(text,text,text,text,text,text) from public,anon,authenticated;
grant execute on function public.mathle_submit_access_request(text,text,text,text,text,text) to authenticated;
revoke execute on function mathle_private.access_requests() from public,anon,authenticated;
grant execute on function mathle_private.access_requests() to authenticated;
create function public.mathle_access_requests() returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.access_requests(); $$;
revoke execute on function public.mathle_access_requests() from public,anon,authenticated;
grant execute on function public.mathle_access_requests() to authenticated;
revoke execute on function mathle_private.decide_access_request(uuid,text) from public,anon,authenticated;
grant execute on function mathle_private.decide_access_request(uuid,text) to authenticated;
create function public.mathle_decide_access_request(p_request_id uuid,p_decision text) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.decide_access_request(p_request_id,p_decision); $$;
revoke execute on function public.mathle_decide_access_request(uuid,text) from public,anon,authenticated;
grant execute on function public.mathle_decide_access_request(uuid,text) to authenticated;
revoke execute on function mathle_private.manage_license(uuid,text) from public,anon,authenticated;
grant execute on function mathle_private.manage_license(uuid,text) to authenticated;
create function public.mathle_manage_license(p_org_id uuid,p_action text) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.manage_license(p_org_id,p_action); $$;
revoke execute on function public.mathle_manage_license(uuid,text) from public,anon,authenticated;
grant execute on function public.mathle_manage_license(uuid,text) to authenticated;
notify pgrst,'reload schema';