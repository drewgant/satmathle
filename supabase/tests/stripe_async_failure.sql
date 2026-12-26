begin;
do $test$ declare owner uuid; oid uuid; oid2 uuid; begin
select auth_user_id into owner from public.mathle_platform_admins limit 1;
if owner is null then raise exception 'No fixture administrator';end if;
perform set_config('request.jwt.claim.sub',owner::text,true);
oid:=(public.mathle_prepare_school_order('Async Failure Fixture',null,false)->>'id')::uuid;
perform public.mathle_bind_checkout(oid,'cs_test_async_fixture');
perform public.mathle_checkout_event('cs_test_async_fixture',null,'failed',false);
if (select status from public.mathle_school_orders where id=oid) is distinct from 'failed' then raise exception 'Failure state did not persist';end if;
oid2:=(public.mathle_prepare_school_order('Async Failure Fixture',null,false)->>'id')::uuid;
if oid2 is null or oid2=oid then raise exception 'Failed checkout cannot retry';end if;
perform public.mathle_bind_checkout(oid2,'cs_test_async_fixture2');
perform public.mathle_fulfill_checkout(oid2,'cs_test_async_fixture2','pi_test_async_fixture2',500000,'usd',false);
perform public.mathle_checkout_event('cs_test_async_fixture2',null,'failed',false);
if (select status from public.mathle_school_orders where id=oid2) is distinct from 'test_paid' then raise exception 'Paid checkout regressed';end if;
if (select organization_id from public.mathle_school_orders where id=oid2) is not null then raise exception 'Sandbox activated real organization';end if;
end $test$;
rollback;
select 'PASS: delayed failure, retry, no paid regression, no live organization' as result;
