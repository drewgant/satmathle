import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";
const db=createClient("https://yargjfdpdlpkrbuuwjao.supabase.co","sb_publishable_qhBwnCswogbfZKsyPCSQDw_IW1Q0Z-x");
const el=id=>document.getElementById(id);
const label={platform_admin:"Platform Administrator",district_admin:"District Administrator",school_admin:"School Administrator",teacher:"Teacher",student:"Student",district:"District",school:"School",class:"Class"};
let checkoutMode=null, checkoutAvailable=false, existingInvoiceOrg=null;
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
 show("newRequestPanel",!context.platform_admin);
 show("requestQueue",true);
 text("requestQueueTitle",context.platform_admin?"Pilot & License Requests":"Your Access Requests");
 text("requestQueueDescription",context.platform_admin?"Pending requests are shown first. Approve a pilot, complimentary license, or an annual invoice only after payment has been received.":"You can return here to check your request. When approved, the organization appears automatically in your dashboard.");
 text("roleBadge",context.platform_admin?label.platform_admin:selected?label[selected.role]:"");
 updateCreate();
 show("emptyScope",!selected);
 show("scopeContents",!!selected);
 if(!selected){
    text("title",context.platform_admin?"Platform Administration":"Educator Dashboard");
    text("emptyTitle",context.platform_admin?"Set up your first organization":"No educator assignments yet");
    text("emptyText",context.platform_admin?"Create a complimentary district or school, or approve an institutional request above.":"Request your free pilot or license above, or redeem an existing staff invitation.");
    status(""); return;
 }
 await loadScope(true);
}

// Printable aggregate report: uses only the authorized overview already loaded.
let reportSnapshot=null;
function printPerformanceReport(snapshot=reportSnapshot){
 if(!snapshot||!selected||snapshot.orgId!==selected.id)return;
 const {data:d,orgName}=snapshot,m=d.metrics;
 const frame=document.createElement("iframe");frame.title="Printable performance report";frame.style.cssText="position:fixed;left:-10000px;top:0;width:900px;height:1100px;border:0";document.body.append(frame);
 const doc=frame.contentDocument;doc.open();doc.write('<!doctype html><html lang="en"><head><title>SAT Mathle Performance Report</title><style>@page{size:letter;margin:0.6in}*{box-sizing:border-box}body{font:12px Arial,sans-serif;color:#172b49;margin:0}h1{font-size:25px;margin:8px 0}h2{font-size:16px;margin:20px 0 8px;color:#174e91}p{line-height:1.5}header{border-bottom:3px solid #174e91;padding-bottom:12px}.metrics{display:grid;grid-template-columns:repeat(4,1fr);gap:8px}.metric{border:1px solid #cbd5e1;padding:10px;border-radius:5px;break-inside:avoid}.metric strong{display:block;font-size:20px;margin:5px 0}table{width:100%;border-collapse:collapse}th,td{text-align:left;padding:7px;border-bottom:1px solid #dce4ef}th{background:#edf2f8}thead{display:table-header-group}tr{break-inside:avoid}svg{display:block;width:100%;height:auto;max-height:210px;margin:0 auto}@media screen{body{padding:24px 28px;max-width:960px;margin:0 auto}.metrics{grid-template-columns:repeat(4,minmax(0,1fr))}}@media screen and (max-width:600px){body{padding:16px}.metrics{grid-template-columns:repeat(2,minmax(0,1fr))}}section{margin-bottom:12px}small{color:#52647d}</style></head><body></body></html>');doc.close();
 const node=(tag,value,parent=doc.body)=>{const e=doc.createElement(tag);if(value!=null)e.textContent=value;parent.append(e);return e;};
 const head=node("header");node("strong","SAT Mathle™ | EDUCATOR ANALYTICS",head);node("h1",snapshot.title||"Math Performance Report",head);node("p",orgName+" • Generated "+new Date().toLocaleDateString(),head);node("small",snapshot.period||"Confidential institutional report • All saved attempts in the selected authorized scope",head);
 node("h2","Performance overview");const grid=node("div");grid.className="metrics";for(const [name,value] of [["Enrolled",fmt(m.enrolled)],["Students tested",fmt(m.tested)],["Participation",pct(m.tested,m.enrolled)],["Average latest estimate",fmt(m.average_score)],["Saved attempts",fmt(m.attempts)],["Average accuracy",m.accuracy==null?"—":fmt(m.accuracy)+"%"],["Average time",time(m.avg_completion_seconds)],["Average growth",fmt(m.average_growth)]]){const card=node("div",null,grid);card.className="metric";node("small",name,card);node("strong",value,card);}
 function table(title,headers,rows){node("h2",title);if(!rows.length){node("p","No recorded data available.");return;}const t=node("table"),th=node("thead",null,t),tr=node("tr",null,th);headers.forEach(h=>node("th",h,tr));const body=node("tbody",null,t);for(const row of rows){const tr=node("tr",null,body);row.forEach(v=>node("td",v,tr));}}
 node("h2","Score progression");const trend=d.trend||[];if(trend.length===1){const p=trend[0];const summary=node("div");summary.className="metric";node("small","Average estimated score on "+p.date,summary);node("strong",fmt(p.average_score),summary);node("p",fmt(p.attempts)+" completed attempts. Score progression will appear when at least two assessment dates are available.",summary);}else if(trend.length>1){const points=trend.slice(-20);const ns="http://www.w3.org/2000/svg",svg=doc.createElementNS(ns,"svg");svg.setAttribute("viewBox","0 0 680 190");svg.setAttribute("role","img");svg.setAttribute("aria-label","Recent average estimated score trend");doc.body.append(svg);const add=(tag,attrs,value)=>{const e=doc.createElementNS(ns,tag);for(const [k,v] of Object.entries(attrs))e.setAttribute(k,v);if(value!=null)e.textContent=value;svg.append(e);};const y=v=>155-(Math.max(200,Math.min(800,Number(v)))-200)*.22;for(const v of [200,400,600,800]){add("line",{x1:40,x2:660,y1:y(v),y2:y(v),stroke:"#dce4ef"});add("text",{x:5,y:y(v)+4,"font-size":10},v);}const x=i=>50+i*600/Math.max(1,points.length-1);add("polyline",{points:points.map((p,i)=>x(i)+","+y(p.average_score)).join(" "),fill:"none",stroke:"#174e91","stroke-width":2});points.forEach((p,i)=>{add("circle",{cx:x(i),cy:y(p.average_score),r:3,fill:"#174e91"});if(points.length<=8||i===0||i===points.length-1||i%Math.ceil(points.length/7)===0)add("text",{x:x(i),y:174,"font-size":10,"text-anchor":"middle",fill:"#52647d"},p.date.slice(5));});node("p","Most recent "+points.length+" assessment dates: "+points[0].date+" to "+points[points.length-1].date+".");}else node("p","No score history yet.");
 table("Math topic accuracy",["Topic","Correct","Questions","Accuracy"],(d.topics||[]).map(t=>[t.topic,fmt(t.correct),fmt(t.questions),pct(t.correct,t.questions)]));
 table("Organization comparison",["Organization","Enrolled","Tested","Participation","Average estimate"],(d.comparisons||[]).map(t=>[t.name,fmt(t.enrolled),fmt(t.tested),pct(t.tested,t.enrolled),fmt(t.average_score)]));
 table("Priority skills for review",["Skill","Questions","Correct","Accuracy"],(d.skills||[]).slice(0,15).map(t=>[t.skill,fmt(t.questions),fmt(t.correct),pct(t.correct,t.questions)]));
 if(snapshot.period){node("h2","Recommended instructional priorities");const weak=(d.skills||[]).filter(x=>x.questions>=5&&x.correct/x.questions<0.6).slice(0,5);if(!weak.length)node("p","Insufficient evidence of priority skills at the current threshold (at least five responses and below 60% accuracy).");else for(const x of weak)node("p","Review "+x.skill+" — "+pct(x.correct,x.questions)+" accuracy across "+x.questions+" responses. Provide targeted practice and reassess.");}
 node("p","Methodology: scores are SAT Mathle estimates, not official SAT scores. Participation is tested students divided by enrolled students. Accuracy includes skipped questions. Growth is based on students with at least two attempts. Topic and skill data require recorded question-level responses. Student names and invitation codes are excluded.");
 const modal=document.createElement("dialog");modal.setAttribute("aria-label",snapshot.title||"Performance report");modal.style.cssText="position:fixed;inset:0;margin:auto;width:min(1000px,96vw);height:92vh;max-height:92vh;padding:0;border:1px solid #cbd5e1;border-radius:12px;background:white;color:#172b49";
 const toolbar=document.createElement("div");toolbar.style.cssText="display:flex;flex-wrap:wrap;gap:10px;align-items:center;padding:12px 16px;border-bottom:1px solid #cbd5e1;background:#f4f7fb";
 const heading=document.createElement("strong");heading.textContent=snapshot.title||"Performance Report";heading.style.flex="1";toolbar.append(heading);
 const button=(name,fn)=>{const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent=name;b.onclick=fn;toolbar.append(b);return b;};
 const print=()=>{frame.contentWindow.focus();frame.contentWindow.print();};
 button("Save as PDF",()=>{print();});button("Print Report",print);button("Close",()=>modal.close());
 const hint=document.createElement("div");hint.textContent="To download a PDF, choose Save as PDF in the print destination.";hint.style.cssText="padding:6px 16px;font-size:12px;color:#52647d";
 modal.append(toolbar,hint);document.body.append(modal);
 // Keep the existing iframe attached: moving it can reset its document.
 frame.style.cssText="position:fixed;inset:auto;left:0;top:0;width:100%;height:100%;border:0;background:white";
 const holder=document.createElement("div");holder.style.cssText="position:relative;flex:1;min-height:0;overflow:hidden";modal.append(holder);
 const source=doc.documentElement.outerHTML;const preview=document.createElement("iframe");preview.title="Performance report preview";preview.style.cssText="width:100%;height:100%;border:0";holder.append(preview);preview.srcdoc=source;
 frame.style.cssText="position:fixed;left:-10000px;top:0;width:900px;height:1100px;border:0";
 modal.addEventListener("close",()=>{frame.remove();modal.remove();},{once:true});modal.showModal();modal.style.display="flex";modal.style.flexDirection="column";
}
const reportButton=document.createElement("button");reportButton.type="button";reportButton.className="secondary";reportButton.textContent="View Performance Report";reportButton.disabled=true;reportButton.onclick=()=>printPerformanceReport();el("scopePanel").append(reportButton);
const periodPanel=document.createElement("div");periodPanel.style.cssText="display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-top:12px";
const periodStart=document.createElement("input"),periodEnd=document.createElement("input");periodStart.type=periodEnd.type="date";periodStart.setAttribute("aria-label","Report start date");periodEnd.setAttribute("aria-label","Report end date inclusive");
const isoDay=d=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,"0"),String(d.getDate()).padStart(2,"0")].join("-");
function setPeriod(days){const end=new Date(),start=new Date(end);start.setDate(start.getDate()-days+1);periodStart.value=isoDay(start);periodEnd.value=isoDay(end);}
setPeriod(7);
const periodStatus=document.createElement("span");periodStatus.setAttribute("role","status");
const periodPrint=document.createElement("button");periodPrint.type="button";periodPrint.className="secondary";periodPrint.textContent="Generate date-range report";
async function generatePeriod(title){if(!selected)return;const org=selected,start=periodStart.value,end=periodEnd.value;if(!start||!end||start>end){periodStatus.textContent="Choose a valid date range.";return;}const a=new Date(start+"T00:00:00"),b=new Date(end+"T00:00:00");b.setDate(b.getDate()+1);periodPrint.disabled=true;periodStatus.textContent="Generating report…";try{const data=await rpc("period_report",{p_org_id:org.id,p_start:a.toISOString(),p_end:b.toISOString()});if(selected?.id!==org.id)return;printPerformanceReport({data,orgId:org.id,orgName:fullPath(org),title,period:start+" through "+end+" (local dates). Participation uses current active enrollment; growth uses repeat attempts within this period."});periodStatus.textContent="Report ready to view.";}catch(e){periodStatus.textContent=e.message;}finally{periodPrint.disabled=false;}}
periodPrint.onclick=()=>generatePeriod("Date-range Performance Report");
for(const [days,name,title] of [[7,"Weekly report","Weekly Performance Report"],[30,"30-day report","30-day Performance Report"]]){const button=document.createElement("button");button.type="button";button.className="secondary";button.textContent=name;button.onclick=()=>{setPeriod(days);generatePeriod(title);};periodPanel.append(button);}
periodPanel.append(periodStart,periodEnd,periodPrint,periodStatus);el("scopePanel").append(periodPanel);
async function loadScope(reset=false){
 if(!selected)return;
 if(reset){offset=0;show("inviteCreated",false);text("newCode","");updateInviteRole();}
 const id=++requestId;
 reportSnapshot=null;reportButton.disabled=true;
 const org=selected;
 const scopeId=org.id;
 text("title",label[org.type]+" Dashboard");text("subtitle",fullPath(org));
 text("scopeDescription","Access: "+label[org.role]+". Student results are restricted to this organization and its descendants.");
 text("comparisonTitle",org.type==="district"?"School Comparison":org.type==="school"?"Class Comparison":"Class Enrollment");
 status("Loading organization data...");
 try{
 const [data,invites,staff,lic]=await Promise.all([rpc("educator_overview",{p_org_id:scopeId,p_offset:offset,p_limit:pageSize}),rpc("list_invites",{p_organization_id:scopeId}),org.role==="teacher"?Promise.resolve([]):rpc("staff_list",{p_org_id:scopeId}),rpc("get_license",{p_org_id:scopeId})]);
 if(id!==requestId)return;
 render(data);reportSnapshot={data,orgId:scopeId,orgName:fullPath(org)};reportButton.disabled=false;renderInvites(invites);renderStaff(staff);renderLicense(lic,org);status("");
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

const requestNames={pilot:"30-day pilot",invoice:"Annual school invoice / purchase order",district_quote:"District quote",nonprofit:"Complimentary nonprofit access",card:"Annual school card payment ($5,000)"};
function setRequestKinds(preferred){
 const role=el("requestRole").value;
 const choices=[{value:"pilot",label:"30-day free pilot"},{value:"nonprofit",label:"Complimentary nonprofit access"}];
 if(role==="school_admin"){
   choices.push({value:"invoice",label:"Annual school license — invoice/PO ($5,000)"});
   if(checkoutAvailable&&checkoutMode==="live")choices.push({value:"card",label:"Annual school license — credit card ($5,000)"});
 }else if(role==="district_admin")choices.push({value:"district_quote",label:"Request customized district quote"});
 setOptions("requestKind",choices,preferred||el("requestKind").value);
 if(preferred==="card"&&!(checkoutAvailable&&checkoutMode==="live"))el("requestKind").value="invoice";
 show("classField",role==="teacher");el("requestClassName").required=role==="teacher";
 el("requestNotes").placeholder=role==="district_admin"?"Number of schools, estimated enrollment":"Number of students, preferred start date";
 updateRequestButton();
}
function updateRequestButton(){
 const card=el("requestKind").value==="card";
 text("requestSubmit",card?"Continue to Secure Card Checkout":"Submit Request");
 text("checkoutHint",el("requestRole").value==="school_admin"&&!(checkoutAvailable&&checkoutMode==="live")?"Card checkout is not yet enabled. You can request an invoice or pilot now.":card?"One-time annual payment via Stripe. No automatic renewal.":"No payment is collected for an access request.");
}
el("requestRole").onchange=()=>{existingInvoiceOrg=null;setRequestKinds();};el("requestKind").onchange=()=>{existingInvoiceOrg=null;updateRequestButton();};el("requestOrgName").oninput=()=>{existingInvoiceOrg=null;};
async function loadCheckout(){
 try{
  const {data,error}=await db.functions.invoke("mathle-checkout",{body:{action:"availability"}});
  if(error)throw error;
  checkoutAvailable=!!data.available;checkoutMode=data.mode;
 }catch(_){checkoutAvailable=false;checkoutMode=null;}
 show("testPurchasePanel",context.platform_admin&&checkoutAvailable&&checkoutMode==="test");
 let choice={};
 try{choice=JSON.parse(localStorage.getItem("satMathleRequestChoice")||"{}");localStorage.removeItem("satMathleRequestChoice");}catch(_){}
 if(choice.time&&Date.now()-choice.time<24*60*60*1000&&["teacher","school_admin","district_admin"].includes(choice.role))el("requestRole").value=choice.role;
 setRequestKinds(choice.kind);
 if(selected) {try{renderLicense(await rpc("get_license",{p_org_id:selected.id}),selected);}catch(_){}}
}
async function startCheckout(schoolName,orgId){
 const {data,error}=await db.functions.invoke("mathle-checkout",{body:{action:"start",school_name:schoolName,organization_id:orgId}});
 if(error)throw new Error("Unable to open card checkout. Request an invoice or contact SAT Mathle.");
 if(data.completed){status(data.message);await loadOrders();return;}
 if(!data.url||new URL(data.url).hostname!=="checkout.stripe.com")throw new Error("Checkout did not return a secure Stripe URL.");
 location.assign(data.url);
}
formHandler("accessRequestForm","requestStatus",async()=>{
 const role=el("requestRole").value,kind=el("requestKind").value;
 if(kind==="card"){await startCheckout(el("requestOrgName").value.trim(),null);return;}
 await rpc("submit_access_request",{p_role:role,p_kind:kind,p_name:el("contactName").value,p_organization:el("requestOrgName").value,p_class:role==="teacher"?el("requestClassName").value:null,p_notes:el("requestNotes").value,p_existing_org:kind==="invoice"?existingInvoiceOrg:null});
 existingInvoiceOrg=null;
 text("requestStatus","Request submitted. Check your dashboard for approval.");el("requestOrgName").value="";el("requestClassName").value="";el("requestNotes").value="";await loadRequests();
});
formHandler("testPurchaseForm","testPurchaseStatus",async()=>startCheckout(el("testSchoolName").value.trim(),null));
async function loadRequests(){
 try{
  const items=await rpc("access_requests");
  const rows=clearRows("requestRows",items.length?"":"No access requests yet.",7);
  for(const x of items){
    const actions=document.createElement("div");actions.style.display="flex";actions.style.gap="6px";actions.style.flexWrap="wrap";
    const s=document.createElement("span");s.textContent=x.status[0].toUpperCase()+x.status.slice(1);actions.append(s);
    if(context.platform_admin&&x.status==="pending"){
      const decision=x.request_kind==="pilot"?"pilot":x.request_kind==="nonprofit"?"complimentary":"annual";
      const title=decision==="pilot"?"Approve 30-day pilot":decision==="complimentary"?"Approve complimentary":"Confirm paid annual";
      actions.append(actionButton(title,async()=>{
       const question=decision==="annual"?"Confirm that payment has been received outside SAT Mathle. Activate one year of institutional access?":"Approve "+x.organization_name+" for "+(decision==="pilot"?"a 30-day pilot":"complimentary access")+"? A new organization and scoped staff access will be created.";
       if(!confirm(question))return;
       try{await rpc("decide_access_request",{p_request_id:x.id,p_decision:decision});await loadContext();await loadRequests();}catch(e){status(e.message,true);}
      }));
      actions.append(actionButton("Decline",async()=>{if(!confirm("Decline this request?"))return;try{await rpc("decide_access_request",{p_request_id:x.id,p_decision:"decline"});await loadRequests();}catch(e){status(e.message,true);}}));
    }
    addRow(rows,[x.organization_name+(x.existing_organization_id?" (renewal)":""),x.contact_name+" ("+x.contact_email+")",label[x.requested_role],requestNames[x.request_kind],date(x.created_at),[x.class_name,x.notes].filter(Boolean).join(" — ")||"—",actions]);
  }
 }catch(e){status("Unable to load access requests: "+e.message,true);}
}
el("refreshRequests").onclick=loadRequests;
async function loadOrders(){
 try{
  const items=await rpc("school_orders");show("ordersPanel",context.platform_admin||items.length>0||!!new URLSearchParams(location.search).get("checkout"));
  const rows=clearRows("orderRows",items.length?"":"No card payments yet.",5);
  for(const x of items)addRow(rows,[x.school_name,"$"+(x.amount_cents/100).toLocaleString("en-US"),x.live_mode?"Live":"Test",date(x.created_at),x.status.replaceAll("_"," ")]);
 }catch(e){text("paymentStatus","Card payment history unavailable: "+e.message);}
}
el("refreshOrders").onclick=loadOrders;
function renderLicense(l,org){
 const k={pilot:"30-day free pilot",annual:"Annual institutional license",complimentary:"Administrator-approved complimentary access"};
 const state=l.status||"unavailable";
 text("licenseSummary",(k[l.kind]||"License")+" · "+state[0].toUpperCase()+state.slice(1)+(l.valid_until?" · Ends "+date(l.valid_until):""));
 text("licenseNotice",state==="active"?"Students can enroll and save organization results while this license is active.":"New enrollments, assessment saves and new subgroups are paused. Existing reports remain available.");
 const controls=el("licenseActions");controls.replaceChildren();
 if(context.platform_admin){
  for(const [action,name] of [[state==="suspended"?"restore":"suspend",state==="suspended"?"Restore license":"Suspend license"],["annual","Record paid annual renewal"],["complimentary","Grant complimentary access"]]){
   const btn=document.createElement("button");btn.className="secondary";btn.type="button";btn.textContent=name;btn.onclick=async()=>{
    if(!confirm(action==="annual"?"Confirm payment has been received. Add one year of access?":name+" for the entire root organization?"))return;
    try{await rpc("manage_license",{p_org_id:org.id,p_action:action});await loadScope();}catch(e){text("licenseStatus",e.message);}
   };controls.append(btn);
  }
 }else if(org.role==="school_admin"&&org.type==="school"&&!org.parent_id){
  const btn=document.createElement("button");btn.className="secondary";btn.type="button";btn.textContent=checkoutAvailable&&checkoutMode==="live"?"Buy / Renew Annual License":"Request Annual Invoice";
  btn.onclick=async()=>{
   if(checkoutAvailable&&checkoutMode==="live"){try{await startCheckout(org.name,org.id);}catch(e){text("licenseStatus",e.message);}}
   else{el("requestRole").value="school_admin";setRequestKinds("invoice");el("requestOrgName").value=org.name;existingInvoiceOrg=org.id;el("requestNotes").value="Renew or upgrade existing school license";el("newRequestPanel").scrollIntoView({behavior:"smooth"});}
  };controls.append(btn);
 }
}

async function init(){
 try{
 const {data,error}=await db.auth.getUser();
 if(error||!data.user){location.replace("login.html");return;}
 currentUser=data.user;show("portal",true);el("contactName").value=data.user.user_metadata?.full_name||"";await loadContext();await Promise.all([loadCheckout(),loadRequests(),loadOrders()]);const checkoutResult=new URLSearchParams(location.search).get("checkout");if(checkoutResult==="complete")text("paymentStatus","Payment submitted. Refresh to see verified payment and automatic activation.");else if(checkoutResult==="canceled")text("paymentStatus","Checkout canceled; no license was activated.");
 }catch(error){status("Unable to load the educator portal: "+error.message,true);}
}
init();
