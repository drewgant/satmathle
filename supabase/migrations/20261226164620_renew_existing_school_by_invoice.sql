alter table public.mathle_access_requests add column existing_organization_id uuid references public.organizations(id) on delete restrict;
-- Retain old signature for clients already loading, delegate to improved path.
create function mathle_private.submit_access_request(p_role text,p_kind text,p_name text,p_organization text,p_class text,p_notes text,p_existing_org uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u auth.users%rowtype; rid uuid; existing_name text;
begin
 select * into u from auth.users where id=auth.uid() and email_confirmed_at is not null;
 if not found then raise exception 'Verify your email and sign in before submitting a request'; end if;
 if p_role is null or p_role not in ('teacher','school_admin','district_admin') or p_kind is null or p_kind not in ('pilot','invoice','district_quote','nonprofit') then raise exception 'Invalid request type'; end if;
 if (p_role='teacher' and p_kind not in ('pilot','nonprofit')) or (p_kind='district_quote' and p_role<>'district_admin') or (p_kind='invoice' and p_role<>'school_admin') then raise exception 'Choose a valid request for your account type'; end if;
 if length(trim(coalesce(p_name,''))) not between 2 and 120 or length(trim(coalesce(p_organization,''))) not between 2 and 120 then raise exception 'Enter your contact and organization names'; end if;
 if p_role='teacher' and length(trim(coalesce(p_class,''))) not between 2 and 120 then raise exception 'Enter your class name'; end if;
 if length(coalesce(p_notes,''))>1000 then raise exception 'Notes must be at most 1000 characters'; end if;
 if p_existing_org is not null then
 if p_role<>'school_admin' or p_kind<>'invoice' then raise exception 'Existing school upgrades require an annual invoice request';end if;
 select name into existing_name from public.organizations where id=p_existing_org and parent_id is null and organization_type='school' and active is true;
 if not found or coalesce(mathle_private.staff_role(p_existing_org),'') not in ('school_admin','platform_admin') then raise exception 'Not authorized to renew this school';end if;
 p_organization:=existing_name;
 elsif p_role='school_admin' and p_kind='invoice' and exists(select 1 from public.organizations o join public.mathle_staff s on o.id=s.organization_id where s.auth_user_id=u.id and s.active and s.role='school_admin' and o.parent_id is null and lower(o.name)=lower(trim(p_organization))) then
 raise exception 'Use the existing school license renewal option';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(u.id::text,0));
 if (select count(*) from public.mathle_access_requests where requester_id=u.id and status='pending')>=5 then raise exception 'You have five pending requests. Wait for review.'; end if;
 insert into public.mathle_access_requests(requester_id,contact_email,contact_name,organization_name,requested_role,request_kind,class_name,notes,existing_organization_id)
 values(u.id,u.email,trim(p_name),trim(p_organization),p_role,p_kind,nullif(trim(p_class),''),nullif(trim(p_notes),''),p_existing_org)
 returning id into rid;
 return jsonb_build_object('id',rid,'status','pending');
exception when unique_violation then raise exception 'You already have a pending request for this organization';
end $$;

create or replace function mathle_private.access_requests() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(r) order by case when r.status='pending' then 0 else 1 end,r.created_at desc),'[]'::jsonb) from
 (select id,contact_name,contact_email,organization_name,requested_role,request_kind,class_name,notes,status,organization_id,existing_organization_id,created_at,decided_at
 from public.mathle_access_requests where requester_id=auth.uid() or mathle_private.is_owner()
 order by case when status='pending' then 0 else 1 end,created_at desc limit 250) r;
$$;

create or replace function mathle_private.decide_access_request(p_request_id uuid,p_decision text) returns jsonb language plpgsql security definer set search_path='' as $$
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
 if r.existing_organization_id is not null then
 if k<>'annual' or not exists(select 1 from public.mathle_staff s where s.auth_user_id=r.requester_id and s.organization_id=r.existing_organization_id and s.role='school_admin' and s.active) then raise exception 'The requester school administrator assignment is no longer valid';end if;
 root:=r.existing_organization_id;
 update public.mathle_organization_licenses set kind='annual',status='active',valid_until=(case when kind='annual' and valid_until>now() then valid_until else now() end)+interval '1 year',payment_order_id=null,updated_by=auth.uid(),updated_at=now() where organization_id=root returning valid_until into exp;
 if not found then raise exception 'School license not found';end if;
 update public.mathle_access_requests set status='approved',organization_id=root,decided_at=now(),decided_by=auth.uid() where id=r.id;
 return jsonb_build_object('status','approved','organization_id',root,'root_id',root,'kind',k,'valid_until',exp);
 end if;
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

revoke execute on function mathle_private.submit_access_request(text,text,text,text,text,text,uuid) from public,anon,authenticated;
grant execute on function mathle_private.submit_access_request(text,text,text,text,text,text,uuid) to authenticated;
create or replace function mathle_private.submit_access_request(p_role text,p_kind text,p_name text,p_organization text,p_class text,p_notes text) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.submit_access_request(p_role,p_kind,p_name,p_organization,p_class,p_notes,null); $$;
create function public.mathle_submit_access_request(p_role text,p_kind text,p_name text,p_organization text,p_class text,p_notes text,p_existing_org uuid) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.submit_access_request(p_role,p_kind,p_name,p_organization,p_class,p_notes,p_existing_org); $$;
revoke execute on function public.mathle_submit_access_request(text,text,text,text,text,text,uuid) from public,anon,authenticated;
grant execute on function public.mathle_submit_access_request(text,text,text,text,text,text,uuid) to authenticated;
notify pgrst,'reload schema';