import { questions } from "./questions.js";
import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";

const supabaseUrl = "https://yargjfdpdlpkrbuuwjao.supabase.co";
const supabaseKey = "sb_publishable_qhBwnCswogbfZKsyPCSQDw_IW1Q0Z-x";

const supabase = createClient(supabaseUrl, supabaseKey);

let currentQuestion = 0;
let answers = new Array(questions.length).fill(null);
let submitting = false;

const startTime = Date.now();
const timeLimit = 360;
let countdown;
const timer = document.getElementById("timer");

const questionCounter = document.getElementById("questionCounter");
const questionTitle = document.getElementById("questionTitle");
const questionText = document.getElementById("questionText");
const answersDiv = document.getElementById("answers");

const prevBtn = document.getElementById("prevBtn");
const nextBtn = document.getElementById("nextBtn");

const letters = ["A","B","C","D","E","S"];

// Question Weights
const weights = [
    0.95,
    0.92,
    0.88,
    0.82,
    0.70,
    0.60,
    0.50,
    0.40,
    0.30,
    0.25
];

function updateProgress(){

    for(let i=0;i<questions.length;i++){

        const step=document.getElementById("step"+i);

        step.classList.remove("current");
        step.classList.remove("completed");

        if(i===currentQuestion){
            step.classList.add("current");
        }

        if(answers[i]!==null){
            step.classList.add("completed");
        }

    }

}

function renderQuestion(){

    const q=questions[currentQuestion];

    questionCounter.textContent=
        `Question ${currentQuestion+1} of ${questions.length}`;

    questionTitle.textContent=q.topic;
    const palette=["#CF9D2C","#A61600","#124D19","#00AEEF","#00CE39","#0A2DFF","#7935F5","#FF8000","#FF36C9","#FF0000"];
    const difficulty=Number(q.difficulty);
    if(Number.isFinite(difficulty)&&difficulty>=1&&difficulty<=10){
        const badge=document.createElement("span");
        badge.textContent="Difficulty "+difficulty+"/10";
        badge.style.cssText="display:inline-block;margin-left:12px;padding:5px 10px;border-radius:6px;font-size:13px;font-weight:600;vertical-align:middle;color:#0f172a;background:white;border:1px solid #dbe2ea;border-left:8px solid "+palette[Math.floor(difficulty)-1];
        if(!Number.isInteger(difficulty)) badge.style.borderRight="8px solid "+palette[Math.ceil(difficulty)-1];
        questionTitle.appendChild(badge);
    }

    let html="";

    if(q.image){

        html+=`
        <img
            src="${q.image}"
            style="
                display:block;
                width:450px;
                max-width:100%;
                height:auto;
                margin:0 auto 30px auto;
                border:2px solid #d1d5db;
                border-radius:12px;
            ">
        `;

    }

    html+=q.question.replace(/\n/g,"<br><br>");

    questionText.innerHTML=html;

    answersDiv.innerHTML="";

    q.choices.forEach((choice,index)=>{

        const div=document.createElement("button");
        div.type="button";
        div.setAttribute("aria-pressed",String(answers[currentQuestion]===letters[index]));
        div.className="answer";

        div.innerHTML=choice;

        if(answers[currentQuestion]===letters[index]){
            div.classList.add("selected");
        }

        div.onclick=()=>{

            if(submitting) return;

            answers[currentQuestion]=letters[index];
            renderQuestion();
            answersDiv.children[index]?.focus();

        };

        answersDiv.appendChild(div);

    });

    prevBtn.disabled=currentQuestion===0;

    nextBtn.textContent=
        currentQuestion===questions.length-1
        ? "Finish Assessment"
        : "Next ▶";

    updateProgress();

}

prevBtn.onclick=()=>{

    if(submitting) return;

    if(currentQuestion>0){

        currentQuestion--;
        renderQuestion();
        questionTitle.tabIndex=-1;questionTitle.focus();

    }

};

nextBtn.onclick=()=>{

    if(submitting) return;

    if(currentQuestion<questions.length-1){

        currentQuestion++;
        renderQuestion();
        questionTitle.tabIndex=-1;questionTitle.focus();

        return;

    }

    submitAssessment();
};

async function submitAssessment(){
    if(submitting) return;
    submitting = true;
    clearInterval(countdown);

    nextBtn.disabled = true;
    prevBtn.disabled = true;

    let correct=0;
    let incorrect=0;
    let skipped=0;

    const values=[];

    questions.forEach((q,i)=>{

        if(answers[i]===null || answers[i]==="S"){

            skipped++;
            values.push(0);

        }

        else if(answers[i]===q.correct){

            correct++;
            values.push(1);

        }

        else{

            incorrect++;
            values.push(-0.33);

        }

    });

    let weightedTotal=0;
    let totalWeight=0;

    for(let i=0;i<questions.length;i++){

        weightedTotal+=values[i]*weights[i];
        totalWeight+=weights[i];

    }

    const weightedPerformance=
        weightedTotal/totalWeight;

    // =====================================
    // HIGHEST EARLY QUESTION PENALTY
    // =====================================

    let earlyMissPenalty = 1;

    if(values[0] !== 1) earlyMissPenalty *= 0.30;
    if(values[1] !== 1) earlyMissPenalty *= 0.50;
    if(values[2] !== 1) earlyMissPenalty *= 0.70;
    if(values[3] !== 1) earlyMissPenalty *= 0.85;
    if(values[4] !== 1) earlyMissPenalty *= 0.92;

    // =====================================
    // HARD QUESTION BONUS
    // =====================================

    let hardQuestionBonus = 0;

    if(values[7] === 1){
        hardQuestionBonus += 10;
    }

    if(values[8] === 1){
        hardQuestionBonus += 30;
    }

    if(values[9] === 1){
        hardQuestionBonus += 20;
    }

    // =====================================
    // SPEED BONUS
    // =====================================

    const elapsedSeconds =
        Math.min(timeLimit, Math.max(0, Math.floor((Date.now() - startTime) / 1000)));

    let speedBonus = 0;

    if(Date.now() - startTime < timeLimit * 1000){
        speedBonus = 20;
    }

    // =====================================
    // BASE SCORE
    // =====================================

    let score = Math.round(
        200 +
        (
            600 *
            (
                weightedPerformance *
                earlyMissPenalty
            )
        )
    );

    score += hardQuestionBonus;
    score += speedBonus;

    // =====================================
    // HELPER FUNCTIONS
    // =====================================

    function firstCorrect(count){

        for(let i=0;i<count;i++){

            if(values[i] !== 1){
                return false;
            }

        }

        return true;

    }

    function correctInFirst(count){

        let total = 0;

        for(let i=0;i<count;i++){

            if(values[i] === 1){
                total++;
            }

        }

        return total;

    }

    // =====================================
    // MINIMUM SCORE FLOORS
    // =====================================

    if(firstCorrect(1)){
        score = Math.max(score,250);
    }

    // A minimum score of 400 applies to any two or more correct answers.
    if(correct >= 2){
        score = Math.max(score,400);
    }

    if(firstCorrect(3)){
        score = Math.max(score,480);
    }

    if(correctInFirst(4) >= 3){
        score = Math.max(score,460);
    }

    if(firstCorrect(4)){
        score = Math.max(score,520);
    }

    if(correctInFirst(5) >= 4){
        score = Math.max(score,500);
    }

    if(firstCorrect(5)){
        score = Math.max(score,560);
    }

    if(correctInFirst(6) >= 5){
        score = Math.max(score,540);
    }

    if(firstCorrect(6)){
        score = Math.max(score,620);
    }

    if(firstCorrect(7)){
        score = Math.max(score,650);
    }

    if(firstCorrect(8)){
        score = Math.max(score,720);
    }

    if(firstCorrect(9)){
        score = Math.max(score,770);
    }

    if(correct === 10){
        score = 800;
    }

    // =====================================
    // PERFECT SCORE BONUS
    // =====================================

    if(
        correct === 10 &&
        elapsedSeconds <= 360
    ){
        score = 800;
    }

    // =====================================
    // SCORE LIMITS
    // =====================================

    if(score < 200){
        score = 200;
    }

    if(score > 800){
        score = 800;
    }

    // =====================================
    // REPORTING VALUES
    // =====================================

    const percentCorrect =
        ((correct / questions.length) * 100).toFixed(1);

    const weightedPercent =
        (weightedPerformance * 100).toFixed(1);

    const minutes =
        Math.floor(elapsedSeconds / 60);

    const seconds =
        elapsedSeconds % 60;

    const elapsedTime =
        `${minutes}:${seconds.toString().padStart(2,"0")}`;

    let summary = "";

    if(score >= 760){

        summary =
            "Excellent! Your SAT Math score is in the top range.";

    }
    else if(score >= 700){

        summary =
            "Very strong performance with only a few weaknesses.";

    }
    else if(score >= 650){

        summary =
            "Good foundation. Continue practicing medium and hard questions.";

    }
    else if(score >= 600){

        summary =
            "Solid progress. Focus on consistency and avoiding early mistakes.";

    }
    else if(score >= 500){

        summary =
            "Developing skills. Strengthen algebra and problem solving.";

    }
    else{

        summary =
            "Focus on mastering the early foundational questions before moving to advanced topics.";

    }

    // =====================================
    // SAVE REPORT LOCALLY
    // =====================================

    // Preserve a snapshot of the actual question metadata. The fingerprint identifies
    // this question set without pretending it is a database assessment UUID.
    const fingerprint = JSON.stringify(questions);
    let version = 2166136261;
    for (let i = 0; i < fingerprint.length; i++) {
        version = Math.imul(version ^ fingerprint.charCodeAt(i), 16777619);
    }
    const assessmentDetails = {
        version: "mathle-" + (version >>> 0).toString(16),
        responses: questions.map((q,i)=>({
            question_number: i+1,
            topic: q.topic,
            skill: q.subtopic,
            lesson: q.lesson,
            difficulty: q.difficulty,
            resource: q.pdf,
            answer: answers[i] === "S" ? null : answers[i],
            status: values[i] === 1 ? "correct" : values[i] === 0 ? "skipped" : "incorrect"
        }))
    };
    const report = {

        score,

        correct,

        incorrect,

        skipped,

        percentCorrect,

        weightedPercent,

        earlyMissPenalty,

        hardQuestionBonus,

        speedBonus,

        elapsedSeconds,

        elapsedTime,

        summary,

        answers,

        values,
        assessmentDetails,
        signedIn: false

    };

    sessionStorage.setItem("satMathleReport", JSON.stringify(report));
    sessionStorage.removeItem("satMathleSaveStatus");

    // =====================================
    // SAVE RESULTS TO SUPABASE
    // =====================================

    nextBtn.textContent = "Saving Results...";

    const controller = new AbortController();

    const timeout = setTimeout(
        () => controller.abort(),
        12000
    );

    try {
        const { data: { session }, error: sessionError } = await supabase.auth.getSession();
        if (sessionError) throw sessionError;

        let studentId = null;
        let organizationId = null;
        if (session) {
            report.signedIn = true;
            sessionStorage.setItem("satMathleReport", JSON.stringify(report));
            const { data: profile, error: profileError } = await supabase
                .from("students")
                .select("id, organization_id, active")
                .eq("auth_user_id", session.user.id)
                .single();
            if (profileError) throw profileError;
            if (!profile || !profile.active) {
                throw new Error("Student profile is not eligible for assessment submissions.");
            }
            studentId = profile.id;
            organizationId = profile.organization_id;
        }

        const payload = {
            assessment_id: "a13b54de-1937-4c39-8e2c-000000000001",
            student_id: studentId,
            organization_id: organizationId,
            correct,
            incorrect,
            skipped,
            raw_score: correct - incorrect * 0.33,
            estimated_score: score,
            completion_time_seconds: elapsedSeconds,
            weighted_performance: weightedPerformance,
            completed_at: new Date().toISOString()
        };

        const save = body => fetch(`${supabaseUrl}/rest/v1/results`, {
            method: "POST",
            headers: {
                apikey: supabaseKey,
                ...(session ? { Authorization: `Bearer ${session.access_token}` } : {}),
                "Content-Type": "application/json",
                Prefer: "return=minimal"
            },
            signal: controller.signal,
            body: JSON.stringify(body)
        });

        let response = await save(studentId
            ? { ...payload, assessment_details: assessmentDetails }
            : payload);
        let saveStatus = "saved";
        if (!response.ok) {
            const problem = await response.json().catch(() => ({}));
            // The migration can be applied separately without breaking today's score saves.
            // Retry ONLY when the API explicitly rejects the unknown column before insert.
            if (studentId && problem.code === "PGRST204" &&
                String(problem.message).includes("assessment_details")) {
                response = await save(payload);
                if (!response.ok) throw new Error(await response.text());
                saveStatus = "saved_summary";
            } else {
                throw new Error(problem.message || "Result save failed (" + response.status + ")");
            }
        }
        sessionStorage.setItem("satMathleSaveStatus", saveStatus);

    } catch(error){

        sessionStorage.setItem("satMathleSaveStatus", "failed");
        alert("Your score is available, but could not be saved to your account or the database.");
        console.error(
            "Unable to save results:",
            error
        );

    } finally {

        clearTimeout(timeout);

        window.location.href = "results.html";

    }

}

function tick(){
    const seconds = Math.max(0, timeLimit - Math.floor((Date.now() - startTime) / 1000));
    timer.textContent = String(Math.floor(seconds/60)).padStart(2,"0") + ":" +
        String(seconds%60).padStart(2,"0");
    if (seconds === 0) submitAssessment();
}

renderQuestion();
countdown = setInterval(tick, 250);
tick();
document.addEventListener("visibilitychange", () => {
    if (!submitting && !document.hidden) tick();
});
