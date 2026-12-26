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
 const data=await result.json();
 if(!result.ok)throw new Error("Stripe request failed ("+result.status+")");
 return data;
}

const hex=(a:ArrayBuffer)=>Array.from(new Uint8Array(a),b=>b.toString(16).padStart(2,"0")).join("");
function same(a:string,b:string){if(a.length!==b.length)return false;let x=0;for(let i=0;i<a.length;i++)x|=a.charCodeAt(i)^b.charCodeAt(i);return x===0;}
async function verified(raw:string,sig:string){
 const fields=sig.split(",").map(x=>x.trim().split("="));
 const ts=fields.find(x=>x[0]==="t")?.[1];
 if(!ts||!/^\d+$/.test(ts)||Math.abs(Date.now()/1000-Number(ts))>300)return false;
 const key=await crypto.subtle.importKey("raw",new TextEncoder().encode(WEBHOOK_SECRET),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
 const digest=hex(await crypto.subtle.sign("HMAC",key,new TextEncoder().encode(ts+"."+raw)));
 return fields.filter(x=>x[0]==="v1").some(x=>same(digest,x[1]||""));
}
Deno.serve(async(req:Request)=>{
 if(req.method!=="POST")return json({error:"Method not allowed"},405);
 if(!(WEBHOOK_SECRET.startsWith("whsec_")&&(live||test)))return json({error:"Webhook not configured"},503);
 const raw=await req.text();
 if(!(await verified(raw,req.headers.get("stripe-signature")||"")))return json({error:"Invalid signature"},400);
 try{
 const event=JSON.parse(raw);
 if(event.livemode!==live)return json({error:"Wrong payment environment"},400);
 const obj=event.data?.object;
 if(event.type==="checkout.session.completed"||event.type==="checkout.session.async_payment_succeeded"){
   // Re-fetch Stripe's payment state, never trust the browser redirect.
   if(!obj?.id||typeof obj.id!=="string"||!obj.id.startsWith("cs_"))return json({received:true});
   const s=await stripe("checkout/sessions/"+encodeURIComponent(obj.id)+"?expand%5B%5D=payment_intent.latest_charge");
   if(s.metadata?.mathle_order_id&&s.client_reference_id===s.metadata.mathle_order_id&&s.payment_status==="paid"&&s.mode==="payment"&&s.livemode===live){
     const pi=s.payment_intent;
     if(!pi?.id||pi.status!=="succeeded"||pi.amount_received!==s.amount_total)throw new Error("Payment intent not settled");
     if(pi.latest_charge?.refunded||pi.latest_charge?.disputed){
       await rpc("mathle_checkout_event",{p_session_id:s.id,p_payment_intent:pi.id,p_state:pi.latest_charge.refunded?"refunded":"disputed",p_live:live});
       return json({received:true});
     }
     await rpc("mathle_fulfill_checkout",{p_order_id:s.metadata.mathle_order_id,p_session_id:s.id,p_payment_intent:pi.id,p_amount:s.amount_total,p_currency:s.currency,p_live:live});
   }
 }else if(event.type==="checkout.session.async_payment_failed"&&obj?.metadata?.mathle_order_id){
   await rpc("mathle_checkout_event",{p_session_id:obj.id,p_payment_intent:null,p_state:"failed",p_live:live});
 }else if(event.type==="checkout.session.expired"&&obj?.metadata?.mathle_order_id){
   await rpc("mathle_checkout_event",{p_session_id:obj.id,p_payment_intent:null,p_state:"expired",p_live:live});
 }else if(event.type==="charge.refunded"&&obj?.refunded&&typeof obj.payment_intent==="string"){
   await rpc("mathle_checkout_event",{p_session_id:null,p_payment_intent:obj.payment_intent,p_state:"refunded",p_live:live});
 }else if(event.type==="charge.dispute.created"&&typeof obj?.payment_intent==="string"){
   await rpc("mathle_checkout_event",{p_session_id:null,p_payment_intent:obj.payment_intent,p_state:"disputed",p_live:live});
 }
 return json({received:true});
 }catch(e){console.error("Stripe webhook processing failed",e instanceof Error?e.message:"unknown");return json({error:"Webhook processing failed"},500);}
});
