-- 관리자 지정: 사이트에서 회원가입을 먼저 한 뒤,
-- 아래 이메일을 내 가입 이메일로 바꾸고 SQL Editor에서 Run.
insert into public.user_roles (user_id, role)
select id, 'admin' from auth.users where email = '여기에-내-이메일@example.com'
on conflict do nothing;

-- 확인: 관리자 목록
select u.email from public.user_roles r join auth.users u on u.id = r.user_id where r.role = 'admin';
