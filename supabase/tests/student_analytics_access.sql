begin;
do $test$
declare
  u1 uuid := gen_random_uuid();
  u2 uuid := gen_random_uuid();
  s1 uuid;
  s2 uuid;
  r1 uuid := gen_random_uuid();
  n integer;
  details jsonb := jsonb_build_object('version','mathle-test', 'responses',
      (select jsonb_agg(jsonb_build_object('question_number',i,'status','correct','topic','Algebra','skill','Test skill')) from generate_series(1,10) i));
begin
  -- Fixtures exist only inside this transaction. No sign-in emails are sent.
  insert into auth.users(id,email,raw_user_meta_data)
  values (u1,'satmathle-test-'||u1||'@example.invalid','{"full_name":"Analytics Test"}'::jsonb),
         (u2,'satmathle-test-'||u2||'@example.invalid','{}'::jsonb);

  select id into s1 from public.students where auth_user_id=u1 and active is true and paid_access=false;
  if s1 is null then raise exception 'Signup trigger failed'; end if;
  perform set_config('request.jwt.claim.sub',u2::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u2,'role','authenticated')::text,true);
  execute 'set local role authenticated';
  insert into public.students(auth_user_id,first_name,last_name,email,organization_id,active,paid_access)
  values(u2,'Fallback','Test','satmathle-test-'||u2||'@example.invalid',null,true,false)
  returning id into s2;
  if s2 is null then raise exception 'Profile creation failed'; end if;
  select count(*) into n from public.students where id=s1;
  if n<>0 then raise exception 'Cross-student profile read allowed'; end if;
  begin
    update public.students set paid_access=true where id=s2;
    raise exception 'Self-granted paid access';
  exception when insufficient_privilege then null;
  end;

  perform set_config('request.jwt.claim.sub',u1::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u1,'role','authenticated')::text,true);
  insert into public.results(id,student_id,correct,incorrect,skipped,raw_score,estimated_score,completion_time_seconds,weighted_performance,completed_at,assessment_details)
  values (r1,s1,10,0,0,10,800,100,1,now(),details);
  select count(*) into n from public.results where id=r1 and assessment_details->>'version'='mathle-test';
  if n<>1 then raise exception 'Own detail not readable'; end if;

  perform set_config('request.jwt.claim.sub',u2::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u2,'role','authenticated')::text,true);
  select count(*) into n from public.results where id=r1;
  if n<>0 then raise exception 'Cross-student result read allowed'; end if;
  begin
    insert into public.results(student_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,assessment_details)
    values(s1,10,0,0,800,100,details);
    raise exception 'Cross-student result insert allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.results(student_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,assessment_details)
    values(s2,10,0,0,800,100,'{"version":"bad","responses":[]}'::jsonb);
    raise exception 'Malformed analytics accepted';
  exception when insufficient_privilege then null;
  end;
  execute 'reset role';
  update public.students set active=false where id=s2;
  execute 'set local role authenticated';
  begin
    insert into public.results(student_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,assessment_details)
    values(s2,10,0,0,800,100,details);
    raise exception 'Inactive student submission allowed';
  exception when insufficient_privilege then null;
  end;
  execute 'reset role';
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims','{"role":"anon"}',true);
  execute 'set local role anon';
  insert into public.results(correct,incorrect,skipped,estimated_score,completion_time_seconds)
  values(5,3,2,560,360);
  begin
    perform count(*) from public.results;
    raise exception 'Anonymous result read allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.results(correct,incorrect,skipped,estimated_score,completion_time_seconds,assessment_details)
    values(10,0,0,800,100,details);
    raise exception 'Anonymous detail submission allowed';
  exception when insufficient_privilege then null;
  end;
  execute 'reset role';
end;
$test$;
rollback;
select 'PASS: signup trigger, client profile fallback, own result read/write, cross-student isolation, paid-access restriction, inactive-account restriction, anonymous compatibility, analytics validation; rolled back fixtures' as test_result;