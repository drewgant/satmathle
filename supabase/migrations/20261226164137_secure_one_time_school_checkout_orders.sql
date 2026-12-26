-- One-time school checkout; provider-only activation. No automatic renewals.
create table public.mathle_school_orders (
 id uuid primary key default gen_random_uuid(),
 purchaser_id uuid not null references auth.users(id) on delete restrict,
 purchaser_email text not null,
 school_name text not null,
 organization_id uuid references public.organizations(id) on delete restrict,
 amount_cents integer not null default 500000 check(amount_cents=500000),
 currency text not null default 'usd' check(currency='usd'),
 live_mode boolean not null,
 status text not null default 'pending' check(status in ('pending','paid','test_paid','expired','refunded','disputed')),
 stripe_session_id text unique,
 stripe_payment_intent text unique,
 created_at timestamptz not null default now(),
 paid_at timestamptz
);
create index mathle_school_orders_purchaser_idx on public.mathle_school_orders(purchaser_id,created_at desc);
create index mathle_school_orders_org_idx on public.mathle_school_orders(organization_id);
alter table public.mathle_school_orders enable row level security;
revoke all on public.mathle_school_orders from public,anon,authenticated;
alter table public.mathle_organization_licenses add constraint mathle_license_payment_order_fk foreign key(payment_order_id) references public.mathle_school_orders(id) on delete restrict;

create function mathle_private.prepare_school_order(p_school_name text,p_organization_id uuid,p_live boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u auth.users%rowtype; o public.mathle_school_orders%rowtype; target public.organizations%rowtype; nm text;
begin
 select * into u from auth.users where id=auth.uid() and email_confirmed_at is not null;
 if not found then raise exception 'Verify your email before purchasing'; end if;
 if p_live is null or (not p_live and not mathle_private.is_owner()) then raise exception 'Test checkout is restricted to the platform administrator';end if;
 perform pg_advisory_xact_lock(hashtextextended(u.id::text,1));
 if p_organization_id is not null then
 select * into target from public.organizations where id=p_organization_id and parent_id is null and organization_type='school' and active is true;
 if not found or coalesce(mathle_private.staff_role(p_organization_id),'') not in ('school_admin','platform_admin') then raise exception 'Only a standalone school administrator may renew this license'; end if;
 nm:=target.name;
 perform pg_advisory_xact_lock(hashtextextended(target.id::text,2));
 if exists(select 1 from public.mathle_school_orders where organization_id=target.id and live_mode=p_live and status='pending' and purchaser_id<>u.id and created_at>now()-interval '24 hours') then raise exception 'Another administrator already has an open checkout for this school';end if;
 else
 nm:=trim(coalesce(p_school_name,''));
 if length(nm) not between 2 and 120 then raise exception 'Enter the school name';end if;
 if p_live and exists(select 1 from public.organizations a join public.mathle_staff s on s.organization_id=a.id where s.auth_user_id=u.id and s.active and s.role='school_admin' and a.parent_id is null and lower(a.name)=lower(nm)) then raise exception 'Use the existing school renewal option instead of creating a duplicate';end if;
 end if;
 select * into o from public.mathle_school_orders where purchaser_id=u.id and live_mode=p_live and status='pending' and organization_id is not distinct from p_organization_id and lower(school_name)=lower(nm)
 and created_at>now()-interval '23 hours' order by created_at desc limit 1;
 if not found then
 if (select count(*) from public.mathle_school_orders where purchaser_id=u.id and status='pending' and created_at>now()-interval '24 hours')>=5 then raise exception 'Too many open checkouts. Complete an existing checkout or try later.';end if;
 insert into public.mathle_school_orders(purchaser_id,purchaser_email,school_name,organization_id,live_mode) values(u.id,u.email,nm,p_organization_id,p_live) returning * into o;
 end if;
 return jsonb_build_object('id',o.id,'email',o.purchaser_email,'school_name',o.school_name,'amount',o.amount_cents,'currency',o.currency,'live_mode',o.live_mode,'session_id',o.stripe_session_id);
end $$;
revoke execute on function mathle_private.prepare_school_order(text,uuid,boolean) from public,anon,authenticated;
grant execute on function mathle_private.prepare_school_order(text,uuid,boolean) to authenticated;
create function public.mathle_prepare_school_order(p_school_name text,p_organization_id uuid,p_live boolean) returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.prepare_school_order(p_school_name,p_organization_id,p_live); $$;
revoke execute on function public.mathle_prepare_school_order(text,uuid,boolean) from public,anon,authenticated;
grant execute on function public.mathle_prepare_school_order(text,uuid,boolean) to authenticated;

create function mathle_private.school_orders() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(o) order by o.created_at desc),'[]'::jsonb) from
 (select id,school_name,organization_id,amount_cents,currency,live_mode,status,created_at,paid_at,
 case when mathle_private.is_owner() then purchaser_email else null end as purchaser_email
 from public.mathle_school_orders where purchaser_id=auth.uid() or mathle_private.is_owner()
 order by created_at desc limit 250) o;
$$;
revoke execute on function mathle_private.school_orders() from public,anon,authenticated;
grant execute on function mathle_private.school_orders() to authenticated;
create function public.mathle_school_orders() returns jsonb language sql security invoker set search_path='' as $$ select mathle_private.school_orders(); $$;
revoke execute on function public.mathle_school_orders() from public,anon,authenticated;
grant execute on function public.mathle_school_orders() to authenticated;

-- Service-only functions. Only a verified Stripe response may invoke these.
create function public.mathle_bind_checkout(p_order_id uuid,p_session_id text) returns boolean language plpgsql security invoker set search_path='' as $$
begin
 if p_session_id is null or p_session_id not like 'cs_%' then raise exception 'Invalid session id';end if;
 update public.mathle_school_orders set stripe_session_id=p_session_id where id=p_order_id and (stripe_session_id is null or stripe_session_id=p_session_id);
 if not found then raise exception 'Checkout session mismatch';end if;return true;
end $$;
revoke execute on function public.mathle_bind_checkout(uuid,text) from public,anon,authenticated;
grant execute on function public.mathle_bind_checkout(uuid,text) to service_role;
grant select,insert,update on public.mathle_school_orders to service_role;
grant select,insert,update on public.mathle_organization_licenses to service_role;
grant select,insert,update on public.organizations to service_role;
grant select,insert,update on public.mathle_staff to service_role;

create function public.mathle_fulfill_checkout(p_order_id uuid,p_session_id text,p_payment_intent text,p_amount integer,p_currency text,p_live boolean) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare o public.mathle_school_orders%rowtype; root uuid; l public.mathle_organization_licenses%rowtype;
begin
 select * into o from public.mathle_school_orders where id=p_order_id for update;
 if not found or p_session_id is null or p_session_id not like 'cs_%' or p_payment_intent is null or p_payment_intent not like 'pi_%' or o.amount_cents is distinct from p_amount or o.currency is distinct from p_currency or o.live_mode is distinct from p_live or (o.stripe_session_id is not null and o.stripe_session_id<>p_session_id) then raise exception 'Payment does not match order';end if;
 if o.status in ('paid','test_paid','refunded','disputed') then return jsonb_build_object('id',o.id,'status',o.status,'organization_id',o.organization_id);end if;
 if not p_live then
 update public.mathle_school_orders set status='test_paid',stripe_session_id=p_session_id,stripe_payment_intent=p_payment_intent,paid_at=now() where id=o.id;
 return jsonb_build_object('id',o.id,'status','test_paid');
 end if;
 root:=o.organization_id;
 if root is null then
 insert into public.organizations(name,organization_type,parent_id,active) values(o.school_name,'school',null,true) returning id into root;
 insert into public.mathle_staff(auth_user_id,organization_id,role,active) values(o.purchaser_id,root,'school_admin',true);
 end if;
 select * into l from public.mathle_organization_licenses where organization_id=root for update;
 if not found then raise exception 'License missing; retry';end if;
 update public.mathle_organization_licenses set kind='annual',status='active',
 valid_until=(case when l.kind='annual' and l.valid_until>now() then l.valid_until else now() end)+interval '1 year',
 payment_order_id=o.id,updated_at=now(),updated_by=null where organization_id=root;
 update public.mathle_school_orders set status='paid',organization_id=root,stripe_session_id=p_session_id,stripe_payment_intent=p_payment_intent,paid_at=now() where id=o.id;
 return jsonb_build_object('id',o.id,'status','paid','organization_id',root);
end $$;
revoke execute on function public.mathle_fulfill_checkout(uuid,text,text,integer,text,boolean) from public,anon,authenticated;
grant execute on function public.mathle_fulfill_checkout(uuid,text,text,integer,text,boolean) to service_role;
create function public.mathle_checkout_event(p_session_id text,p_payment_intent text,p_state text,p_live boolean) returns boolean language plpgsql security invoker set search_path='' as $$
declare o public.mathle_school_orders%rowtype;
begin
 if p_state not in ('expired','refunded','disputed') then raise exception 'Invalid state';end if;
 select * into o from public.mathle_school_orders where live_mode=p_live and
 ((p_session_id is not null and stripe_session_id=p_session_id) or (p_payment_intent is not null and stripe_payment_intent=p_payment_intent)) for update;
 if not found then return false;end if;
 if p_state='expired' and o.status<>'pending' then return true;end if;
 if p_state in ('refunded','disputed') and o.status not in ('paid','test_paid','refunded','disputed') then return false;end if;
 update public.mathle_school_orders set status=p_state where id=o.id;
 if p_state in ('refunded','disputed') and o.live_mode then
 update public.mathle_organization_licenses set status='suspended',updated_at=now() where organization_id=o.organization_id and payment_order_id=o.id;
 end if;
 return true;
end $$;
revoke execute on function public.mathle_checkout_event(text,text,text,boolean) from public,anon,authenticated;
grant execute on function public.mathle_checkout_event(text,text,text,boolean) to service_role;
notify pgrst,'reload schema';