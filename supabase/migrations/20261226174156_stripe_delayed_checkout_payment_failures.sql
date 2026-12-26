-- Support delayed payment failures from Stripe Checkout.
alter table public.mathle_school_orders drop constraint mathle_school_orders_status_check;
alter table public.mathle_school_orders add constraint mathle_school_orders_status_check check(status in ('pending','paid','test_paid','expired','failed','refunded','disputed'));
create or replace function public.mathle_checkout_event(p_session_id text,p_payment_intent text,p_state text,p_live boolean) returns boolean language plpgsql security invoker set search_path='' as $$
declare o public.mathle_school_orders%rowtype;
begin
 if p_state not in ('expired','failed','refunded','disputed') then raise exception 'Invalid state';end if;
 select * into o from public.mathle_school_orders where live_mode=p_live and
 ((p_session_id is not null and stripe_session_id=p_session_id) or (p_payment_intent is not null and stripe_payment_intent=p_payment_intent)) for update;
 if not found then return false;end if;
 if p_state in ('expired','failed') and o.status<>'pending' then return true;end if;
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
