begin;
do $test$
declare
 owner_id uuid;
 student1 uuid:=gen_random_uuid(); student2 uuid:=gen_random_uuid(); teacher uuid:=gen_random_uuid(); schooladmin uuid:=gen_random_uuid(); districtadmin uuid:=gen_random_uuid();
 d1 uuid;d2 uuid;sc1 uuid;sc2 uuid;c1 uuid;c2 uuid;s1 uuid;s2 uuid;
 code_d text;code_s text;code_c text;code_c2 text;code_t text;code_school text;code_district text;code_bad text;
 invite jsonb; report jsonb; n integer;
 detail jsonb:=jsonb_build_object('version','fixture','responses',(select jsonb_agg(jsonb_build_object('question_number',i,'topic','Algebra','skill','Equations','status','correct')) from generate_series(1,10) i));
begin
 select auth_user_id into owner_id from public.mathle_platform_admins limit 1;
 if owner_id is null then raise exception 'Missing platform administrator';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 (student1,'student1-'||student1||'@example.invalid',now(),'{"full_name":"Test Student One"}'),
 (student2,'student2-'||student2||'@example.invalid',now(),'{"full_name":"Test Student Two"}'),
 (teacher,'teacher-'||teacher||'@example.invalid',now(),'{"full_name":"Test Teacher"}'),
 (schooladmin,'school-'||schooladmin||'@example.invalid',now(),'{"full_name":"Test School Admin"}'),
 (districtadmin,'district-'||districtadmin||'@example.invalid',now(),'{"full_name":"Test District Admin"}');
 select id into s1 from public.students where auth_user_id=student1;
 select id into s2 from public.students where auth_user_id=student2;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 d1:=(public.mathle_create_organization('Test District A','district',null)->>'id')::uuid;
 d2:=(public.mathle_create_organization('Test District B','district',null)->>'id')::uuid;
 sc1:=(public.mathle_create_organization('Test School A','school',d1)->>'id')::uuid;
 sc2:=(public.mathle_create_organization('Test School B','school',d2)->>'id')::uuid;
 c1:=(public.mathle_create_organization('Test Class A','class',sc1)->>'id')::uuid;
 c2:=(public.mathle_create_organization('Test Class B','class',sc2)->>'id')::uuid;
 code_d:=public.mathle_create_invite(d1,'student',null,20,30)->>'code';
 code_s:=public.mathle_create_invite(sc1,'student',null,20,30)->>'code';
 code_c:=public.mathle_create_invite(c1,'student',null,20,30)->>'code';
 code_c2:=public.mathle_create_invite(c2,'student',null,20,30)->>'code';
 code_t:=public.mathle_create_invite(c1,'teacher','teacher-'||teacher||'@example.invalid',1,30)->>'code';
 code_school:=public.mathle_create_invite(sc1,'school_admin','school-'||schooladmin||'@example.invalid',1,30)->>'code';
 code_district:=public.mathle_create_invite(d1,'district_admin','district-'||districtadmin||'@example.invalid',1,30)->>'code';
 invite:=public.mathle_create_invite(c1,'student',null,1,30);
 code_bad:=invite->>'code';
 perform public.mathle_revoke_invite((invite->>'id')::uuid);
 perform set_config('request.jwt.claim.sub',student1::text,true);
 begin
   perform public.mathle_create_organization('Unauthorized','district',null);
   raise exception 'Unexpected unauthorized organization creation';
 exception when raise_exception then if sqlerrm='Unexpected unauthorized organization creation' then raise;end if;
 end;
 begin
   perform public.mathle_redeem_invite(code_t,'staff');
   raise exception 'Unexpected wrong-email staff enrollment';
 exception when raise_exception then if sqlerrm='Unexpected wrong-email staff enrollment' then raise;end if;
 end;
 begin
   perform public.mathle_redeem_invite(code_bad,'student');
   raise exception 'Unexpected revoked invitation accepted';
 exception when raise_exception then if sqlerrm='Unexpected revoked invitation accepted' then raise;end if;
 end;
 insert into public.results(student_id,organization_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,completed_at,assessment_details) values(s1,null,10,0,0,400,300,now()-interval '4 days',detail);
 perform public.mathle_redeem_invite(code_d,'student');
 insert into public.results(student_id,organization_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,completed_at,assessment_details) values(s1,d1,10,0,0,500,300,now()-interval '3 days',detail);
 perform public.mathle_redeem_invite(code_s,'student');
 insert into public.results(student_id,organization_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,completed_at,assessment_details) values(s1,sc1,10,0,0,600,300,now()-interval '2 days',detail);
 perform public.mathle_redeem_invite(code_c,'student');
 insert into public.results(student_id,organization_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,completed_at,assessment_details) values(s1,c1,10,0,0,700,300,now()-interval '1 day',detail);
 if jsonb_array_length(public.mathle_student_organization()->'path')<>3 then raise exception 'Student hierarchy incorrect';end if;
 select count(*) into n from public.results where student_id=s1;
 if n<>4 then raise exception 'Student lost personal history';end if;
 begin
   perform public.mathle_redeem_invite(code_c2,'student');
   raise exception 'Unexpected unrelated organization transfer';
 exception when raise_exception then if sqlerrm='Unexpected unrelated organization transfer' then raise;end if;
 end;
 begin
   insert into public.results(student_id,organization_id,correct,incorrect,skipped,estimated_score,completion_time_seconds)
   values(s1,c2,10,0,0,800,90);
   raise exception 'Unexpected cross-organization submission';
 exception when insufficient_privilege then null;
 end;
 perform set_config('request.jwt.claim.sub',student2::text,true);
 perform public.mathle_redeem_invite(code_c2,'student');
 insert into public.results(student_id,organization_id,correct,incorrect,skipped,estimated_score,completion_time_seconds,completed_at,assessment_details) values(s2,c2,10,0,0,800,250,now(),detail);
 perform set_config('request.jwt.claim.sub',teacher::text,true);
 perform public.mathle_redeem_invite(code_t,'staff');
 report:=public.mathle_educator_overview(c1,0,50);
 if (report#>>'{metrics,enrolled}')::int<>1 or (report#>>'{metrics,attempts}')::int<>1 or (report#>>'{metrics,average_score}')::numeric<>700 or jsonb_array_length(report->'topics')<>1 then raise exception 'Teacher scope failed: %',report;end if;
 begin
  perform public.mathle_educator_overview(c2,0,50); raise exception 'Unexpected cross-district report';
 exception when raise_exception then if sqlerrm='Unexpected cross-district report' then raise;end if;
 end;
 select count(*) into n from public.results where student_id=s1;
 if n<>0 then raise exception 'Teacher bypassed scoped RPC';end if;
 perform public.mathle_create_invite(c1,'student',null,25,30);
 begin
   perform public.mathle_create_invite(c1,'teacher','other@example.invalid',1,30);raise exception 'Unexpected teacher privilege escalation';
 exception when raise_exception then if sqlerrm='Unexpected teacher privilege escalation' then raise;end if;
 end;
 perform set_config('request.jwt.claim.sub',schooladmin::text,true);
 perform public.mathle_redeem_invite(code_school,'staff');
 report:=public.mathle_educator_overview(sc1,0,50);
 if (report#>>'{metrics,attempts}')::int<>2 or (report#>>'{metrics,average_score}')::numeric<>700 then raise exception 'School scope failed: %',report;end if;
 perform set_config('request.jwt.claim.sub',districtadmin::text,true);
 perform public.mathle_redeem_invite(code_district,'staff');
 report:=public.mathle_educator_overview(d1,0,50);
 if (report#>>'{metrics,attempts}')::int<>3 or (report#>>'{metrics,average_score}')::numeric<>700 then raise exception 'District scope failed: %',report;end if;
 begin
  perform public.mathle_educator_overview(d2,0,50);raise exception 'Unexpected other district report';
 exception when raise_exception then if sqlerrm='Unexpected other district report' then raise;end if;
 end;
 perform public.mathle_revoke_staff(c1,teacher);
 perform set_config('request.jwt.claim.sub',teacher::text,true);
 begin
   perform public.mathle_educator_overview(c1,0,50);raise exception 'Unexpected revoked staff access';
 exception when raise_exception then if sqlerrm='Unexpected revoked staff access' then raise;end if;
 end;
 execute 'reset role';
end $test$;
rollback;
select 'PASS: district, school and class enrollment; student history; role-scoped analytics; cross-organization and staff-invitation isolation; revocation; all fixtures rolled back' as result;