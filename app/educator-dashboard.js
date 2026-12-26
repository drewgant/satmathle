import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";
const db=createClient("https://yargjfdpdlpkrbuuwjao.supabase.co","sb_publishable_qhBwnCswogbfZKsyPCSQDw_IW1Q0Z-x");
const el=id=>document.getElementById(id);
const label={platform_admin:"Platform Administrator",district_admin:"District Administrator",school_admin:"School Administrator",teacher:"Teacher",student:"Student",district:"District",school:"School",class:"Class"};
let context={platform_admin:false,organizations:[]}, selected=null, offset=0, roster=[], chart=null, requestId=0, currentUser=null;
const pageSize=50;
const fmt=v=>v==null?"—":Number(v).toLocaleString("en-US",{maximumFractionDigits:1});
const pct=(v,n)=>n?Math.round(Number(v||0)/Number(n)*100)+"%":"—";
const date=v=>v?new Date(v).toLocaleDateString("en-US",{month:"short",day:"numeric",year:"numeric"}):"—";
const time=v=>v==null?"—":Math.floor(v/60)+":"+String(Math.round(v)%60).padStart(2,"0");
const show=(id,visible)=>el(id).classList.toggle("hidden",!visible);
function text(id,value){el(id).textContent=value??"";}
function status(message,error=false){text("pageStatus",message);el("pageStatus").classList.toggle("error",error);show("pageStatus",!!message);}
async function rpc(name,args={}){const {data,error}=await db.rpc("mathle_"+name,args);if(error)throw error;return data;}
function option(text,value){let o=document.createElement("option");o.textContent=text;o.value=value;return o;}
function setOptions(id,items,preferred){const e=el(id);e.replaceChildren(...items.map(x=>option(x.label,x.value)));if(items.some(x=>x.value===preferred))e.value=preferred;}
function fullPath(o){const parts=[o.name];let parent=o.parent_id;while(parent&&parts.length<4){let next=context.organizations.find(x=>x.id===parent);if(!next)break;parts.unshift(next.name);parent=next.parent_id;}return parts.join(" › ");}
function addRow(tbody,values){const tr=document.createElement("tr");for(const value of values){const td=document.createElement("td");if(value instanceof Node)td.append(value);else td.textContent=value??"—";tr.append(td);}tbody.append(tr);}
function clearRows(id,empty,cols){const e=el(id);e.replaceChildren();if(empty){const tr=document.createElement("tr");const td=document.createElement("td");td.colSpan=cols;td.textContent=empty;td.className="empty";tr.append(td);e.append(tr);}return e;}
function actionButton(name,fn){const b=document.createElement("button");b.className="danger";b.type="button";b.textContent=name;b.addEventListener("click",fn);return b;}
function metric(title,value,caption){const c=document.createElement("div");c.className="card";const h=document.createElement("div");h.className="metric-label";h.textContent=title;const v=document.createElement("div");v.className="metric-value";v.textContent=value;const p=document.createElement("div");p.className="small";p.textContent=caption;c.append(h,v,p);return c;}
function updateCreate(){
 const nonTeachers=context.organizations.filter(o=>o.role!=="teacher");
 const types=[];
 if(context.platform_admin)types.push({label:"District",value:"district"});
 if(context.platform_admin||nonTeachers.some(o=>o.type==="district"))types.push({label:"School",value:"school"});
 if(nonTeachers.some(o=>o.type==="school"))types.push({label:"Class",value:"class"});
 show("createPanel",types.length>0);
 if(!types.length)return;
 const existing=el("orgType").value;
 setOptions("orgType",types,existing|| (selected?.type==="district"?"school":selected?.type==="school"?"class":"district"));
 updateParent();
}
function updateParent(){
 const type=el("orgType").value;
 let options=[];
 if(context.platform_admin&&(type==="district"||type==="school"))options.push({label:type==="district"?"Root district":"Standalone school",value:""});
 if(type!=="district")options.push(...context.organizations.filter(o=>o.role!=="teacher"&&o.type===(type==="school"?"district":"school")).map(o=>({label:fullPath(o),value:o.id})));
 setOptions("orgParent",options,selected?.id||"");
}
el("orgType").addEventListener("change",updateParent);
function updateInviteRole(){
 const roles=[{label:"Student",value:"student"}];
 if(selected.role!=="teacher")roles.push({value:selected.type==="district"?"district_admin":selected.type==="school"?"school_admin":"teacher",label:label[selected.type==="district"?"district_admin":selected.type==="school"?"school_admin":"teacher"]});
 setOptions("inviteRole",roles,"student");inviteFields();
}
function inviteFields(){
 const student=el("inviteRole").value==="student";
 el("inviteEmail").required=!student;
 show("usesField",student);
 el("inviteUses").disabled=!student;
}
el("inviteRole").addEventListener("change",inviteFields);
async function loadContext(preferred){
 context=await rpc("portal_context");
 context.organizations=context.organizations||[];
 const list=context.organizations.map(o=>({label:fullPath(o)+" · "+label[o.type],value:o.id}));
 setOptions("scope",list,preferred||selected?.id);
 show("scopePanel",list.length>0);
 selected=context.organizations.find(o=>o.id===el("scope").value)||null;
 show("roleBadge",context.platform_admin||!!selected);
 text("roleBadge",context.platform_admin?label.platform_admin:selected?label[selected.role]:"");
 updateCreate();
 show("emptyScope",!selected);
 show("scopeContents",!!selected);
 if(!selected){
    text("title",context.platform_admin?"Platform Administration":"Educator Dashboard");
    text("emptyTitle",context.platform_admin?"Set up your first organization":"No educator assignments yet");
    text("emptyText",context.platform_admin?"Create a district or standalone school above. Then create classes and issue enrollment codes.":"Redeem your staff invitation above. A student account alone does not grant educator access.");
    status(""); return;
 }
 await loadScope(true);
}
async function loadScope(reset=false){
 if(!selected)return;
 if(reset){offset=0;show("inviteCreated",false);text("newCode","");updateInviteRole();}
 const id=++requestId;
 const org=selected;
 const scopeId=org.id;
 text("title",label[org.type]+" Dashboard");text("subtitle",fullPath(org));
 text("scopeDescription","Access: "+label[org.role]+". Student results are restricted to this organization and its descendants.");
 text("comparisonTitle",org.type==="district"?"School Comparison":org.type==="school"?"Class Comparison":"Class Enrollment");
 status("Loading organization data...");
 try{
 const [data,invites,staff]=await Promise.all([rpc("educator_overview",{p_org_id:scopeId,p_offset:offset,p_limit:pageSize}),rpc("list_invites",{p_organization_id:scopeId}),org.role==="teacher"?Promise.resolve([]):rpc("staff_list",{p_org_id:scopeId})]);
 if(id!==requestId)return;
 render(data);renderInvites(invites);renderStaff(staff);status("");
 }catch(error){if(id===requestId)status(error.message,true);}
}
function render(d){
 const m=d.metrics;
 el("metrics").replaceChildren(
 metric("Enrolled Students",fmt(m.enrolled),"Active student accounts"),
 metric("Students Tested",fmt(m.tested),pct(m.tested,m.enrolled)+" participation"),
 metric("Average Latest Score",fmt(m.average_score),"Latest assessment per tested student"),
 metric("Assessments Completed",fmt(m.attempts),"All saved attempts, including retakes"),
 metric("Average Accuracy",m.accuracy==null?"—":fmt(m.accuracy)+"%","Correct answers / all questions"),
 metric("Average Completion Time",time(m.avg_completion_seconds),"Minutes:seconds"),
 metric("Average Score Growth",m.average_growth==null?"—":(m.average_growth>0?"+":"")+fmt(m.average_growth),"Students with 2+ attempts"),
 metric("Detailed Attempts",fmt(m.detailed_attempts),"Attempts with topic and skill data"));
 if(chart){chart.destroy();chart=null;}
 show("chartBox",d.trend.length>0&&!!window.Chart);
 show("trendEmpty",!d.trend.length||!window.Chart);
 text("trendEmpty",d.trend.length?"Chart unavailable. Latest average: "+fmt(d.trend[d.trend.length-1].average_score):"No assessment results yet.");
 if(d.trend.length&&window.Chart){chart=new Chart(el("chart"),{type:"line",data:{labels:d.trend.map(x=>x.date),datasets:[{label:"Average estimated score",data:d.trend.map(x=>x.average_score),borderColor:"#2563eb",backgroundColor:"#dbeafe",pointRadius:4,tension:.2,fill:true}]},options:{responsive:true,maintainAspectRatio:false,scales:{y:{min:200,max:800,ticks:{stepSize:100}}}}});}
 const topics=el("topics");topics.replaceChildren();text("detailCount",fmt(m.detailed_attempts)+" detailed assessments");
 if(!d.topics.length){const p=document.createElement("p");p.className="empty";p.textContent="Topic analytics will appear after students complete assessments.";topics.append(p);}
 for(const t of d.topics){const box=document.createElement("div");box.className="topic-row";const head=document.createElement("div");head.className="topic-title";const name=document.createElement("span");name.textContent=t.topic;const value=document.createElement("span");value.textContent=pct(t.correct,t.questions)+" ("+t.correct+"/"+t.questions+")";head.append(name,value);const bar=document.createElement("div");bar.className="bar";const fill=document.createElement("i");fill.style.width=pct(t.correct,t.questions);if(t.correct/t.questions<.6)fill.style.background="#d97706";else if(t.correct/t.questions>=.8)fill.style.background="#16a34a";bar.append(fill);box.append(head,bar);topics.append(box);}
 const compare=clearRows("comparisonRows",d.comparisons.length?"":"No subgroups or enrolled students.",5);
 for(const x of d.comparisons)addRow(compare,[x.name,fmt(x.enrolled),fmt(x.tested),pct(x.tested,x.enrolled),fmt(x.average_score)]);
 roster=d.roster||[];const rows=clearRows("rosterRows",roster.length?"":"No students enrolled in this organization.",8);
 for(const x of roster)addRow(rows,[(x.first_name||"")+" "+(x.last_name||""),x.organization,x.grade??"—",fmt(x.attempts),fmt(x.latest_score),x.attempts>1?String(x.latest_score-x.first_score):"—",x.accuracy==null?"—":fmt(x.accuracy)+"%",date(x.last_completed)]);
 text("pageInfo",m.enrolled?("Showing "+(offset+1)+"–"+Math.min(offset+roster.length,m.enrolled)+" of "+m.enrolled):"No students");
 el("prev").disabled=offset===0;el("next").disabled=offset+roster.length>=m.enrolled;el("export").disabled=!roster.length;
 const skills=clearRows("skills",d.skills.length?"":"No question-level skills recorded yet.",6);
 for(const x of d.skills)addRow(skills,[x.skill,fmt(x.questions),fmt(x.correct),fmt(x.incorrect),fmt(x.skipped),pct(x.correct,x.questions)]);
}
function renderInvites(items){
 const rows=clearRows("inviteRows",items.length?"":"No invitations created for this organization.",6);
 for(const x of items){
    let state=!x.active?"Revoked":new Date(x.expires_at)<=new Date()?"Expired":x.use_count>=x.max_uses?"Used":"Active";
    let action=state==="Active"?actionButton("Revoke",async()=>{if(!confirm("Revoke this invitation? Existing enrollments will remain."))return;try{await rpc("revoke_invite",{p_invite_id:x.id});await loadScope();}catch(e){status(e.message,true);}}):"—";
    addRow(rows,[label[x.role]||x.role,x.email||"Any verified student",x.use_count+" / "+x.max_uses,date(x.expires_at),state,action]);
 }
}
function canRevoke(target){return target.user_id!==currentUser.id&&(selected.role==="platform_admin"||(selected.role==="district_admin"&&["school_admin","teacher"].includes(target.role))||(selected.role==="school_admin"&&target.role==="teacher"));}
function renderStaff(items){
 show("staffPanel",selected.role!=="teacher");
 const rows=clearRows("staffRows",items.length?"":"No staff assigned directly.",4);
 for(const x of items)addRow(rows,[x.email,label[x.role],x.active?"Active":"Revoked",x.active&&canRevoke(x)?actionButton("Revoke access",async()=>{if(!confirm("Revoke this person's educator access to this organization?"))return;try{await rpc("revoke_staff",{p_org_id:selected.id,p_user_id:x.user_id});await loadScope();}catch(e){status(e.message,true);}}):"—"]);
}
el("scope").addEventListener("change",()=>{selected=context.organizations.find(o=>o.id===el("scope").value);updateCreate();loadScope(true);});
el("prev").onclick=()=>{offset=Math.max(0,offset-pageSize);loadScope();};el("next").onclick=()=>{offset+=pageSize;loadScope();};
function csv(v){let s=String(v??"");if(/^[=+@\-\t\r]/.test(s))s="'"+s;return '"'+s.replaceAll('"','""')+'"';}
el("export").onclick=()=>{
 const lines=[["Student","Organization","Grade","Attempts","Latest score","First score","Accuracy","Last assessment"],...roster.map(x=>[(x.first_name||"")+" "+(x.last_name||""),x.organization,x.grade,x.attempts,x.latest_score,x.first_score,x.accuracy,x.last_completed])];const a=document.createElement("a");const url=URL.createObjectURL(new Blob([lines.map(x=>x.map(csv).join(",")).join("\r\n")],{type:"text/csv;charset=utf-8"}));a.href=url;a.download="satmathle-roster.csv";a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
};
function formHandler(id,statusId,fn){el(id).addEventListener("submit",async e=>{e.preventDefault();const b=e.currentTarget.querySelector("button[type=submit],button:not([type])");b.disabled=true;text(statusId,"Working...");try{await fn();}catch(error){text(statusId,error.message||"Unable to complete action.");}finally{b.disabled=false;}});}
formHandler("createOrg","createStatus",async()=>{
 const d=await rpc("create_organization",{p_name:el("orgName").value,p_type:el("orgType").value,p_parent_id:el("orgParent").value||null});
 el("orgName").value="";text("createStatus","Created "+d.name+".");await loadContext(d.id);
});
formHandler("redeemStaff","joinStatus",async()=>{
 const d=await rpc("redeem_invite",{p_code:el("staffCode").value.trim(),p_kind:"staff"});
 el("staffCode").value="";text("joinStatus","Joined "+d.name+" as "+label[d.role]+".");await loadContext(d.organization_id);
});
formHandler("createInvite","inviteStatus",async()=>{
 const orgId=selected.id;const role=el("inviteRole").value;
 const d=await rpc("create_invite",{p_organization_id:orgId,p_role:role,p_email:el("inviteEmail").value.trim()||null,p_max_uses:role==="student"?Number(el("inviteUses").value):1,p_days:Number(el("inviteDays").value)});
 if(selected?.id!==orgId){text("inviteStatus","Invitation created. Select its organization and issue another code if needed.");return;}
 text("newCode",d.code);el("invitePortal").href=role==="student"?"student-login.html":"login.html";text("copyStatus","Expires "+date(d.expires_at)+". Share with the intended recipients only.");show("inviteCreated",true);text("inviteStatus","Invitation created.");await loadScope();
});
el("copyCode").onclick=async()=>{try{await navigator.clipboard.writeText(el("newCode").textContent);text("copyStatus","Code copied.");}catch(e){text("copyStatus","Select and copy the code above.");}};
el("logout").onclick=async()=>{const {error}=await db.auth.signOut();if(error){status(error.message,true);return;}sessionStorage.removeItem("satMathleReport");sessionStorage.removeItem("satMathleSaveStatus");location.replace("login.html");};
async function init(){
 try{
 const {data,error}=await db.auth.getUser();
 if(error||!data.user){location.replace("login.html");return;}
 currentUser=data.user;show("portal",true);await loadContext();
 }catch(error){status("Unable to load the educator portal: "+error.message,true);}
}
init();
