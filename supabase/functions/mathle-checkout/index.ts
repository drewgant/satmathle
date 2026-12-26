const PROJECT_URL=Deno.env.get("SUPABASE_URL")!;
const PUBLIC_KEY=Deno.env.get("SUPABASE_ANON_KEY")||JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS")||"{}").default;
const SERVICE_KEY=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
const STRIPE_KEY=Deno.env.get("STRIPE_SECRET_KEY")||"";
const WEBHOOK_SECRET=Deno.env.get("STRIPE_WEBHOOK_SECRET")||"";
const live=/^(sk|rk)_live_/.test(STRIPE_KEY);
const test=/^(sk|rk)_test_/.test(STRIPE_KEY);
const ready=WEBHOOK_SECRET.startsWith("whsec_")&&((live&&Deno.env.get("MATHLE_ENABLE_LIVE_CHECKOUT")==="true")||(test&&Deno.env.get("MATHLE_ENABLE_TEST_CHECKOUT")==="true"));
const origs=["https://satmathle.com","https://www.satmathle.com"];
const CORS=(origin:string|null)=>({"Access-Control-Allow-Origin":origin&&origs.includes(origin)?origin:origs[0],"Access-Control-Allow-Headers":"authorization, apikey, content-type, x-client-info","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"});
function json(data:unknown,status=200,headers:Record<string,string>={}){return new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json",...headers}});}
async function rpc(name:string,body:Record<string,unknown>,token?:string){
 const key=token?PUBLIC_KEY:SERVICE_KEY;
 const h:Record<string,string>={"apikey":key,"Content-Type":"application/json"};
 if(token)h.Authorization=token;else if(!key.startsWith("sb_secret_"))h.Authorization="Bearer "+key;
 const result=await fetch(PROJECT_URL+"/rest/v1/rpc/"+name,{method:"POST",headers:h,body:JSON.stringify(body)});
 const data=await result.json().catch(()=>null);
 if(!result.ok)throw new Error(token?(data?.message||"Unable to complete request"):"Database request failed");
 return data;
}
async function stripe(path:string,body?:URLSearchParams,idempotency?:string){
 const headers:Record<string,string>={Authorization:"Bearer "+STRIPE_KEY,"Stripe-Version":"2026-12-16.endive"};
 if(body)headers["Content-Type"]="application/x-www-form-urlencoded";
 if(idempotency)headers["Idempotency-Key"]=idempotency;
 const result=await fetch("https://api.stripe.com/v1/"+path,{method:body?"POST":"GET",headers,body});
 const data=await result.json().catch(()=>null);
 if(!result.ok||!data){
   const safe=(v:unknown)=>typeof v==="string"&&/^[A-Za-z0-9_\-.[\]]{1,140}$/.test(v)?v:undefined;
   console.error("Mathle Stripe error",JSON.stringify({status:result.status,type:safe(data?.error?.type),code:safe(data?.error?.code),param:safe(data?.error?.param),requestId:safe(result.headers.get("request-id"))}));
   throw new Error("Stripe request failed ("+result.status+")");
 }
 return data;
}

Deno.serve(async(req:Request)=>{
 const origin=req.headers.get("origin"),headers=CORS(origin);
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers});
 if(req.method!=="POST"|| (origin&&!origs.includes(origin)))return json({error:"Request not allowed"},405,headers);
 const token=req.headers.get("authorization")||"";
 if(!token.startsWith("Bearer "))return json({error:"Sign in first"},401,headers);
 const userResponse=await fetch(PROJECT_URL+"/auth/v1/user",{headers:{apikey:PUBLIC_KEY,Authorization:token}});
 if(!userResponse.ok)return json({error:"Sign in again"},401,headers);
 const user=await userResponse.json();
 if(!user.email_confirmed_at)return json({error:"Confirm your email first"},403,headers);
 try{
  const body=await req.json();
  const ctx=await rpc("mathle_portal_context",{},token);
  const available=ready&&(live||ctx.platform_admin===true);
  if(body.action==="availability")return json({available,mode:available?(live?"live":"test"):null},200,headers);
  if(body.action!=="start")return json({error:"Unknown action"},400,headers);
  if(!available)return json({error:"Card checkout is not yet enabled. Request an invoice or free pilot instead."},503,headers);
  const request={p_school_name:String(body.school_name||""),p_organization_id:body.organization_id||null,p_live:live};
  let order=await rpc("mathle_prepare_school_order",request,token);
  let session;
  if(order.session_id){
    session=await stripe("checkout/sessions/"+encodeURIComponent(order.session_id));
    if(session.status==="expired"){
      await rpc("mathle_checkout_event",{p_session_id:session.id,p_payment_intent:null,p_state:"expired",p_live:live});
      order=await rpc("mathle_prepare_school_order",request,token);session=null;
    }
  }
  if(!session){
    const p=new URLSearchParams({
     mode:"payment",integration_identifier:"sat_mathle_school_qxvmyzpt",
     customer_email:order.email,client_reference_id:order.id,
     "line_items[0][price_data][currency]":"usd","line_items[0][price_data][unit_amount]":String(order.amount),
     "line_items[0][price_data][product_data][name]":"SAT Mathle annual school license",
     "line_items[0][price_data][product_data][description]":"One year of school access. No automatic renewal.",
     "line_items[0][quantity]":"1","metadata[mathle_order_id]":order.id,
     "payment_intent_data[metadata][mathle_order_id]":order.id,
     success_url:"https://satmathle.com/app/dashboard.html?checkout=complete",
     cancel_url:"https://satmathle.com/app/dashboard.html?checkout=canceled"
    });
    // Sandbox checkout uses standard Stripe processing; live Managed Payments/tax configuration is a separate launch decision.
    if(test)p.set("managed_payments[enabled]","false");
    session=await stripe("checkout/sessions",p,"mathle-school-"+order.id+(test?"-standard-v1":""));
    await rpc("mathle_bind_checkout",{p_order_id:order.id,p_session_id:session.id});
  }
  if(session.status==="complete")return json({completed:true,message:"Payment submitted. Refresh your dashboard after confirmation."},200,headers);
  if(session.status!=="open"||!session.url||new URL(session.url).hostname!=="checkout.stripe.com")throw new Error("Checkout is unavailable");
  return json({url:session.url},200,headers);
 }catch(e){return json({error:e instanceof Error?e.message:"Unable to start checkout"},400,headers);}
});
