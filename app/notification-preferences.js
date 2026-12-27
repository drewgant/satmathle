import {createClient} from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";
const db=createClient("https://yargjfdpdlpkrbuuwjao.supabase.co","sb_publishable_py0yHleucE1fMnmK0Xq0XQ_Tb1rJ6-z");
const box=document.getElementById("mathle-notifications");
const field=box.dataset.preference;
const toggle=box.querySelector("input"), status=box.querySelector("[role=status]");
async function init(){
const {data:{user},error}=await db.auth.getUser();
if(error||!user)return;
const result=await db.from("mathle_notification_preferences").select(field).eq("user_id",user.id).maybeSingle();
if(result.error){box.hidden=false;status.textContent="Preferences unavailable.";return;}
toggle.checked=Boolean(result.data?.[field]);toggle.disabled=false;box.hidden=false;
toggle.addEventListener("change",async()=>{const value=toggle.checked;toggle.disabled=true;status.textContent="Saving…";try{const {error}=await db.from("mathle_notification_preferences").upsert({user_id:user.id,[field]:value},{onConflict:"user_id"});if(error)throw error;status.textContent="Preference saved.";}catch{toggle.checked=!value;status.textContent="Could not save. Try again.";}finally{toggle.disabled=false;}});
}
init().catch(()=>{status.textContent="Preferences unavailable.";});
