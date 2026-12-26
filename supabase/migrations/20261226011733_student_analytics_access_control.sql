-- Limit browser roles to the actions used by SAT Mathle's public/student app.
revoke all privileges on table public.students from anon;
revoke delete, update, truncate, references, trigger on table public.students from authenticated;
revoke select, update, delete, truncate, references, trigger on table public.results from anon;
revoke update, delete, truncate, references, trigger on table public.results from authenticated;
grant select, insert on table public.students to authenticated;
grant select, insert on table public.results to authenticated;
grant insert on table public.results to anon;

-- Signup function is a trigger, not a public RPC; the trigger owner retains access.
revoke execute on function public.create_student_profile() from public, anon, authenticated;

-- Minimize repeated authorization lookups and prevent inactive students from submitting.
alter policy "Students can view own profile" on public.students
using (auth_user_id = (select auth.uid()));
alter policy "Students can create own free profile" on public.students
with check (auth_user_id = (select auth.uid()) and paid_access = false and organization_id is null and active is true);

alter policy "Students can view own results" on public.results
using (student_id in (select id from public.students where auth_user_id = (select auth.uid())));
alter policy "Students can save own results" on public.results
with check (
    student_id in (select id from public.students where auth_user_id = (select auth.uid()) and organization_id is null and active is true)
    and organization_id is null and assessment_id is null
    and estimated_score between 200 and 800
    and correct between 0 and 10 and incorrect between 0 and 10 and skipped between 0 and 10
    and correct + incorrect + skipped = 10 and completion_time_seconds >= 0
    and (
      assessment_details is null or (
        jsonb_typeof(assessment_details) = 'object'
        and jsonb_typeof(assessment_details->'version') = 'string'
        and case when jsonb_typeof(assessment_details->'responses') = 'array'
                 then jsonb_array_length(assessment_details->'responses') = 10 else false end
        and octet_length(assessment_details::text) <= 65536
      )
    )
);
alter policy "Allow anonymous assessment submissions" on public.results
with check (
    student_id is null and organization_id is null and assessment_id is null
    and assessment_details is null and estimated_score between 200 and 800
    and correct between 0 and 10 and incorrect between 0 and 10 and skipped between 0 and 10
    and correct + incorrect + skipped = 10 and completion_time_seconds >= 0
);
