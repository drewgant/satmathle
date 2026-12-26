begin;
do $test$
declare owner uuid; buyer uuid:=gen_random_uuid(); request_id uuid; root uuid; order_id uuid; v jsonb;
begin
 select auth_user_id into owner from public.mathle_platform_admins limit 1;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(buyer,'renew-'||buyer||'@example.invalid',now(),'{}');
 perform set_config('request.jwt.claim.sub',buyer::text,true);
 request_id:=(public.mathle_submit_access_request('school_admin','pilot','Fixture Buyer','Renewal Fixture',null,'',null)->>'id')::uuid;
 perform set_config('request.jwt.claim.sub',owner::text,true);
 root:=(public.mathle_decide_access_request(request_id,'pilot')->>'organization_id')::uuid;
 perform set_config('request.jwt.claim.sub',buyer::text,true);
 request_id:=(public.mathle_submit_access_request('school_admin','invoice','Fixture Buyer','Renewal Fixture',null,'',root)->>'id')::uuid;
 perform set_config('request.jwt.claim.sub',owner::text,true);
 v:=public.mathle_decide_access_request(request_id,'annual');
 if (v->>'organization_id')::uuid<>root or (select count(*) from public.organizations where name='Renewal Fixture')<>1 then raise exception 'FAIL duplicate renewal';end if;
 perform set_config('request.jwt.claim.sub',buyer::text,true);
 order_id:=(public.mathle_prepare_school_order('Service Fixture',null,true)->>'id')::uuid;
 perform set_config('mathle.test.order_id',order_id::text,true);
end $test$;
set local role service_role;
select public.mathle_bind_checkout(current_setting('mathle.test.order_id')::uuid,'cs_service_fixture');
select public.mathle_fulfill_checkout(current_setting('mathle.test.order_id')::uuid,'cs_service_fixture','pi_service_fixture',500000,'usd',true);
reset role;
rollback;
select 'PASS: approved pilot upgrades in place, Stripe service role can bind and fulfill; fixtures rolled back' as result;