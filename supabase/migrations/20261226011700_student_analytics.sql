-- SAT Mathle: optional question-level analytics for the existing results table.
-- Apply once in the SAT Mathle Supabase project. No existing rows or policies are deleted.
-- Existing results RLS must already be enabled; refuse to change a table without it.
begin;
do $$
begin
  if not exists (
    select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname='results' and c.relrowsecurity
  ) then
    raise exception 'results row-level security must be enabled before adding analytics';
  end if;
end $$;
alter table public.results add column if not exists assessment_details jsonb;
create index if not exists results_student_completed_idx
  on public.results (student_id, completed_at);
comment on column public.results.assessment_details is
  'Client-reported version and per-question outcomes for personal practice analytics; not independently verified scores.';
commit;
notify pgrst, 'reload schema';
