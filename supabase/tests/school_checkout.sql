begin;
do $test$
declare owner_id uuid; buyer uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid(); ord uuid; tst uuid; root uuid; v jsonb; n integer;
begin
 select auth_user_id into owner_id from public.mathle_platform_admins limit 1;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(buyer,'buyer-'||buyer||'@example.invalid',now(),'{}'),(outsider,'other-'||outsider||'@example.invalid',now(),'{}');
 perform set_config('request.jwt.claim.sub',buyer::text,true);
 ord:=(public.mathle_prepare_school_order('Checkout Fixture',null,true)->>'id')::uuid;
 if (public.mathle_prepare_school_order('Checkout Fixture',null,true)->>'id')::uuid<>ord then raise exception 'FAIL duplicate order'; end if;
 if has_function_privilege('authenticated','public.mathle_fulfill_checkout(uuid,text,text,integer,text,boolean)','execute') or has_function_privilege('anon','public.mathle_fulfill_checkout(uuid,text,text,integer,text,boolean)','execute') then raise exception 'FAIL public activation';end if;
 perform set_config('request.jwt.claim.sub',outsider::text,true);
 if jsonb_array_length(public.mathle_school_orders())<>0 then raise exception 'FAIL order privacy';end if;
 begin perform public.mathle_fulfill_checkout(ord,'cs_fixture','pi_fixture',1,'usd',true);raise exception 'FAIL wrong amount';exception when raise_exception then if sqlerrm='FAIL wrong amount' then raise;end if;end;
 v:=public.mathle_fulfill_checkout(ord,'cs_fixture','pi_fixture',500000,'usd',true);root:=(v->>'organization_id')::uuid;
 if v->>'status'<>'paid' or not mathle_private.organization_has_access(root) then raise exception 'FAIL activation';end if;
 if (public.mathle_fulfill_checkout(ord,'cs_fixture','pi_fixture',500000,'usd',true)->>'organization_id')::uuid<>root then raise exception 'FAIL replay';end if;
 perform set_config('request.jwt.claim.sub',buyer::text,true);
 if mathle_private.staff_role(root)<>'school_admin' then raise exception 'FAIL buyer role';end if;
 perform public.mathle_checkout_event(null,'pi_fixture','refunded',true);
 if mathle_private.organization_has_access(root) then raise exception 'FAIL refund';end if;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 tst:=(public.mathle_prepare_school_order('Test Fixture',null,false)->>'id')::uuid;
 v:=public.mathle_fulfill_checkout(tst,'cs_test_fixture','pi_test_fixture',500000,'usd',false);
 if v->>'status'<>'test_paid' or exists(select 1 from public.organizations where name='Test Fixture') then raise exception 'FAIL test created live access';end if;
end $test$;
rollback;
select 'PASS: price and ownership checks, private orders, idempotent activation, refund suspension, test checkout grants no access; fixtures rolled back' as result;