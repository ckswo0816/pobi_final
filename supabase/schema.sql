-- =====================================================================
-- POBI 징검다리 노트 - Supabase 데이터베이스 설정
-- Supabase 대시보드 > SQL Editor > New query 에 전체를 붙여 넣고 Run.
-- 여러 번 실행해도 안전하도록 만들었어요(이미 있는 건 건너뜀).
-- =====================================================================

-- 한국 날짜(오늘) 계산용
create or replace function public.kst_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date $$;

-- ---------------------------------------------------------------------
-- 1. 회원 정보, 관리자 권한
-- ---------------------------------------------------------------------
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  nick        text not null unique check (char_length(nick) between 2 and 30),
  dong        text default '' check (char_length(dong) <= 40),
  loc_ok      boolean not null default false,          -- 위치 정보 이용 동의
  space       text not null default '베란다',
  floor       int check (floor between 1 and 99),
  sun         text not null default '양지',
  lvl         text not null default '쉬움',
  skin        text not null default 'bee' check (skin in ('bee','butterfly')),
  pos_la      double precision,
  pos_ln      double precision,
  pos_public  boolean not null default false,          -- 이웃 지도에 내 화분 위치 공개
  banned      boolean not null default false,
  joined      date not null default public.kst_today(),
  created_at  timestamptz not null default now()
);

create table if not exists public.user_roles (
  user_id uuid references auth.users(id) on delete cascade,
  role    text not null check (role in ('admin','user')),
  primary key (user_id, role)
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.user_roles where user_id = auth.uid() and role = 'admin')
$$;

create or replace function public.is_active() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and not banned)
$$;

-- 회원가입하면 프로필 자동 생성 (가입 화면에서 보낸 정보 사용)
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  n text := nullif(trim(m->>'nick'), '');
begin
  n := btrim(regexp_replace(coalesce(n, ''), '\s+', ' ', 'g'));
  if n !~ '^[가-힣A-Za-z0-9_ ]{2,20}$' or n ~* '(관리자|운영자|admin|pobi)' then
    n := '이웃 ' || floor(random()*9000+1000)::int;
  end if;
  -- 닉네임이 겹치면 숫자를 붙임
  while exists (select 1 from public.profiles where nick = n) loop
    n := left(n, 26) || floor(random()*900+100)::int;
  end loop;
  insert into public.profiles (id, nick, dong, loc_ok, space, floor, sun, skin)
  values (
    new.id, n,
    left(coalesce(m->>'dong', ''), 40),
    coalesce((m->>'loc_ok')::boolean, false),
    coalesce(nullif(m->>'space', ''), '베란다'),
    nullif(m->>'floor', '')::int,
    coalesce(nullif(m->>'sun', ''), '양지'),
    case when m->>'skin' = 'butterfly' then 'butterfly' else 'bee' end
  );
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- 회원은 관리자용 칸(banned)을 스스로 바꿀 수 없음
create or replace function public.guard_profile() returns trigger
language plpgsql as $$
begin
  if not public.is_admin() then
    new.banned := old.banned;
    new.joined := old.joined;
  end if;
  return new;
end $$;
drop trigger if exists guard_profile on public.profiles;
create trigger guard_profile before update on public.profiles
  for each row execute function public.guard_profile();

-- 닉네임 바꾸기: 형식 확인 후, 이미 쓴 글과 댓글의 이름도 함께 바꿈
create or replace function public.on_nick_change() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.nick is distinct from old.nick then
    new.nick := btrim(regexp_replace(new.nick, '\s+', ' ', 'g'));
    if new.nick !~ '^[가-힣A-Za-z0-9_ ]{2,20}$' then
      raise exception '닉네임은 한글, 영문, 숫자로 2~20자까지 쓸 수 있어요';
    end if;
    if new.nick ~* '(관리자|운영자|admin|pobi)' and not public.is_admin() then
      raise exception '쓸 수 없는 단어가 들어 있어요';
    end if;
    perform set_config('pobi.bypass', 'on', true);
    update public.posts set nick = new.nick where user_id = new.id;
    update public.comments set nick = new.nick where user_id = new.id;
    perform set_config('pobi.bypass', '', true);
  end if;
  return new;
end $$;
drop trigger if exists on_nick_change on public.profiles;
create trigger on_nick_change before update of nick on public.profiles
  for each row execute function public.on_nick_change();

-- ---------------------------------------------------------------------
-- 2. 점수 내역 (점수는 서버에서만 적립)
-- ---------------------------------------------------------------------
create table if not exists public.point_ledger (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  d          date not null default public.kst_today(),
  why        text not null,
  p          int  not null,
  key        text not null,                 -- 같은 이유로 두 번 적립되지 않게 하는 열쇠
  created_at timestamptz not null default now(),
  unique (user_id, key)
);

create or replace function public.award(uid uuid, k text, w text, pts int) returns void
language sql security definer set search_path = public as $$
  insert into public.point_ledger (user_id, key, why, p) values (uid, k, w, pts)
  on conflict (user_id, key) do nothing
$$;
revoke execute on function public.award(uuid, text, text, int) from public, anon, authenticated;

-- 체험하기: 구독 중인 회원만 50,000점을 한 번 받음
create or replace function public.trial_points() returns int
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); n int;
begin
  if uid is null or not public.is_active() then raise exception '회원만 체험할 수 있어요'; end if;
  if not exists (select 1 from public.subscriptions where user_id = uid and active) then
    raise exception '구독 회원만 체험할 수 있어요. 구독하고 와 주세요!';
  end if;
  insert into public.point_ledger (user_id, key, why, p) values (uid, 'trial', '체험하기 포인트', 50000)
  on conflict (user_id, key) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.trial_points() from public, anon;
grant execute on function public.trial_points() to authenticated;

-- 실물 혜택(쿠폰, 입장권, 굿즈 등) 지급 목록. 운영자가 관리자 페이지에서 발송 상태를 바꿔요
create table if not exists public.perks (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  key        text not null,
  name       text not null,
  status     text not null default '대기' check (status in ('대기','발송','완료','취소')),
  created_at timestamptz not null default now(),
  unique (user_id, key)
);
create or replace function public.give_perk(uid uuid, k text, nm text) returns void
language sql security definer set search_path = public as $$
  insert into public.perks (user_id, key, name) values (uid, k, nm) on conflict (user_id, key) do nothing
$$;
revoke execute on function public.give_perk(uuid, text, text) from public, anon, authenticated;

-- 등급 보상: 누적 점수가 기준을 넘으면 한 번만 지급 (사이트 main.js의 GRADE_RULE과 같게)
--   2,000점(애벌레): 식물 영양제 쿠폰 / 5,000점(일벌·번데기): +500점
--   10,000점(숫벌·노랑나비): +3,500점 / 25,000점(여왕벌·호랑나비): +5,000점
create or replace function public.on_ledger() returns trigger
language plpgsql security definer set search_path = public as $$
declare e int; bf boolean;
begin
  select coalesce(sum(p), 0) into e from public.point_ledger where user_id = new.user_id;
  select skin = 'butterfly' into bf from public.profiles where id = new.user_id;
  if e >= 2000 then
    perform public.give_perk(new.user_id, 'grade:2000', '식물 영양제 쿠폰 (애벌레 등급)');
  end if;
  if e >= 5000 then
    perform public.award(new.user_id, 'grade:5000', case when bf then '번데기' else '일벌' end || ' 등급 달성 보너스', 500);
  end if;
  if e >= 10000 then
    perform public.award(new.user_id, 'grade:10000', case when bf then '노랑나비' else '숫벌' end || ' 등급 달성 보너스', 3500);
  end if;
  if e >= 25000 then
    perform public.award(new.user_id, 'grade:25000', case when bf then '호랑나비' else '여왕벌' end || ' 등급 달성 보너스', 5000);
  end if;
  return new;
end $$;
drop trigger if exists on_ledger on public.point_ledger;
create trigger on_ledger after insert on public.point_ledger
  for each row execute function public.on_ledger();

-- ---------------------------------------------------------------------
-- 3. 내 화분, 곤충 방문 기록
-- ---------------------------------------------------------------------
create table if not exists public.pots (
  id         bigint generated always as identity primary key,
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  pid        int  not null,                 -- pobi-data.js 식물 id
  last       date not null default public.kst_today(),  -- 마지막 물 준 날
  created_at timestamptz not null default now()
);
-- 화분 이름 (내가 붙이는 별명, 12자까지)
alter table public.pots add column if not exists name text check (name is null or char_length(name) <= 12);

create table if not exists public.insect_logs (
  id         bigint generated always as identity primary key,
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  d          date not null default public.kst_today(),
  pn         text not null check (char_length(pn) <= 40),    -- 식물 이름
  ins        text not null check (char_length(ins) <= 40),   -- 곤충 이름
  memo       text default '' check (char_length(memo) <= 200),
  img        text check (img is null or char_length(img) <= 200000),  -- 줄인 사진(약 320px)
  created_at timestamptz not null default now()
);

create or replace function public.on_insect_log() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.award(new.user_id, 'firstlog', '첫 곤충 방문 기록', 100);
  if new.d = public.kst_today() then perform public.quest_done(new.user_id, 'diary'); end if;
  return new;
end $$;
drop trigger if exists on_insect_log on public.insect_logs;
create trigger on_insect_log after insert on public.insect_logs
  for each row execute function public.on_insect_log();

-- ---------------------------------------------------------------------
-- 4. 출석, 오늘 할 일
-- ---------------------------------------------------------------------
create table if not exists public.attendance (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  d       date not null default public.kst_today(),
  primary key (user_id, d)
);

create or replace function public.on_attendance() returns trigger
language plpgsql security definer set search_path = public as $$
declare n int := 0; x date := new.d;
begin
  if new.d <> public.kst_today() then
    raise exception '오늘 날짜만 출석할 수 있어요';
  end if;
  perform public.award(new.user_id, 'att:' || new.d, '출석', 5);
  while exists (select 1 from public.attendance where user_id = new.user_id and d = x) loop
    n := n + 1; x := x - 1;
  end loop;
  if n in (7, 15, 30) then
    perform public.award(new.user_id, 'streak:' || new.d, '연속 출석 ' || n || '일째 보너스',
      case n when 7 then 10 when 15 then 15 else 20 end);
  end if;
  return new;
end $$;
drop trigger if exists on_attendance on public.attendance;
create trigger on_attendance after insert on public.attendance
  for each row execute function public.on_attendance();

create or replace function public.quest_name(k text) returns text
language sql immutable as $$
  select case k
    when 'diary'   then '화분 일지 한 줄 남기기'
    when 'photo'   then '커뮤니티에 화분 사진 자랑하기'
    when 'comment' then '이웃 글에 다정한 댓글 남기기'
    when 'water'   then '목마른 화분에 물 주기'
    when 'leaf'    then '잎 건강 살펴보기'
    when 'flower'  then '동네 꽃 산책 기록'
    when 'prune'   then '마른 잎 정리하기'
    when 'soil'    then '흙 촉촉함 체크'
    when 'sun'     then '햇빛 자리 점검'
    when 'watch'   then '곤충 방문 기록하기'
    else k end
$$;

-- 오늘의 퀘스트: 고정 3개 + 랜덤 2개 (회원과 날짜로 정해져 하루 동안 같음)
create or replace function public.today_quests(uid uuid) returns text[]
language sql stable as $$
  select array['diary','photo','comment'] ||
         array(select k from unnest(array['water','leaf','flower','prune','soil','sun']) as k
               order by md5(uid::text || public.kst_today()::text || k) limit 2)
$$;
create or replace function public.my_quests() returns text[]
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then null else public.today_quests(auth.uid()) end
$$;

create table if not exists public.todo_logs (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  d       date not null default public.kst_today(),
  kind    text not null,                      -- 퀘스트 이름 (서버만 기록)
  primary key (user_id, d, kind)
);
-- 예전 버전에서 업데이트할 때: 퀘스트 종류 제한 해제
alter table public.todo_logs drop constraint if exists todo_logs_kind_check;

create or replace function public.on_todo() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.d <> public.kst_today() then
    raise exception '오늘 할 일만 체크할 수 있어요';
  end if;
  perform public.award(new.user_id, 'todo:' || new.d || ':' || new.kind,
    '오늘 할 일: ' || public.quest_name(new.kind), 10);
  return new;
end $$;
drop trigger if exists on_todo on public.todo_logs;
create trigger on_todo after insert on public.todo_logs
  for each row execute function public.on_todo();

-- 오늘 할 일(퀘스트)은 회원이 직접 체크할 수 없고, 아래 행동을 하면 서버가 자동으로 체크함
--   diary   : 화분 일지 기록 (insect_logs 또는 plant_logs 추가)
--   photo   : 사진을 붙인 커뮤니티 글 (posts 추가, img 있음)
--   comment : 커뮤니티 댓글이나 답글 (comments 추가)
--   water   : '물 줬어요' (pots.last를 오늘로) 또는 물 줄 화분이 없으면 water_auto()
--   leaf, flower, prune, soil, sun : 그 종류로 식물 기록 (plant_logs.kind)
-- 퀘스트를 바꿀 때는 quest_name(), today_quests(), 아래 트리거, 사이트 main.js의 QUESTS를 같이 바꿔요.
create or replace function public.quest_done(uid uuid, k text) returns void
language sql security definer set search_path = public as $$
  insert into public.todo_logs (user_id, d, kind)
  select uid, public.kst_today(), k where k = any(public.today_quests(uid))
  on conflict do nothing
$$;

-- 식물별 물 주기 간격(일). 사이트 pobi-data.js의 식물 목록과 같게
create table if not exists public.plant_water (pid int primary key, w int not null);
insert into public.plant_water (pid, w) values (1,4), (9,4), (10,5), (11,5), (12,5), (5,3), (4,4), (13,5), (14,5), (15,5), (7,5), (16,4), (17,5), (18,2), (19,2), (20,3), (21,3), (22,2), (23,2), (2,3), (8,4), (24,5), (25,3)
on conflict (pid) do update set w = excluded.w;
alter table public.plant_water enable row level security;
drop policy if exists "물주기 간격 보기" on public.plant_water;
create policy "물주기 간격 보기" on public.plant_water for select using (true);

-- 물 주기 퀘스트: 오늘 물 줄 화분이 하나도 없으면 자동 완료 (true면 완료 처리됨)
create or replace function public.water_auto() returns boolean
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null or not ('water' = any(public.today_quests(uid))) then return false; end if;
  if exists (select 1 from public.pots po left join public.plant_water w on w.pid = po.pid
             where po.user_id = uid and po.last + coalesce(w.w, 3) <= public.kst_today()) then
    return false;
  end if;
  perform public.quest_done(uid, 'water');
  return true;
end $$;
revoke execute on function public.quest_done(uuid, text) from public, anon, authenticated;

create or replace function public.on_pot_water() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.last = public.kst_today() then perform public.quest_done(new.user_id, 'water'); end if;
  return new;
end $$;
drop trigger if exists on_pot_water on public.pots;
create trigger on_pot_water after update of last on public.pots
  for each row execute function public.on_pot_water();

-- ---------------------------------------------------------------------
-- 5. 리워드샵, 구독
-- ---------------------------------------------------------------------
create table if not exists public.shop_items (
  id     text primary key,
  n      text not null,
  cost   int  not null check (cost > 0),
  stock  int,                                   -- 비워 두면 재고 제한 없음
  active boolean not null default true
);
insert into public.shop_items (id, n, cost) values
  ('wrap','밀랍랩 3종 세트',8000), ('coffee','커피 쿠폰',2000), ('eco','친환경 수세미',5000),
  ('nutri','식물 영양제 4개 세트',2000), ('can','미니 물뿌리개',1500)
on conflict (id) do nothing;
-- 2026-12 가격 변경 (예전 가격 그대로일 때만 바꿈. 관리자 페이지에서 바꾼 값은 유지)
update public.shop_items set cost = 8000 where id = 'wrap'   and cost = 800;
update public.shop_items set cost = 2000 where id = 'coffee' and cost = 1500;
update public.shop_items set cost = 5000 where id = 'eco'    and cost = 600;
update public.shop_items set cost = 2000 where id = 'nutri'  and cost = 1000;
update public.shop_items set cost = 1500 where id = 'can'    and cost = 2000;
update public.shop_items set n = '식물 영양제 4개 세트' where id = 'nutri';

create table if not exists public.orders (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  item_id    text not null references public.shop_items(id),
  item_name  text not null,
  cost       int  not null,
  d          date not null default public.kst_today(),
  status     text not null default '접수' check (status in ('접수','발송','완료','취소')),
  created_at timestamptz not null default now()
);

create or replace function public.balance(uid uuid) returns int
language sql stable security definer set search_path = public as $$
  select (coalesce((select sum(p) from public.point_ledger where user_id = uid), 0)
        - coalesce((select sum(cost) from public.orders where user_id = uid and status <> '취소'), 0))::int
$$;

create or replace function public.buy(item text) returns int
language plpgsql security definer set search_path = public as $$
declare it public.shop_items; uid uuid := auth.uid();
begin
  if uid is null or not public.is_active() then raise exception '회원만 교환할 수 있어요'; end if;
  perform pg_advisory_xact_lock(hashtext(uid::text));     -- 동시에 두 번 눌러도 한 번만
  select * into it from public.shop_items where id = item and active;
  if not found then raise exception '없는 상품이에요'; end if;
  if it.stock is not null and it.stock <= 0 then raise exception '재고가 없어요'; end if;
  if public.balance(uid) < it.cost then raise exception '점수가 부족해요'; end if;
  insert into public.orders (user_id, item_id, item_name, cost) values (uid, it.id, it.n, it.cost);
  if it.stock is not null then update public.shop_items set stock = stock - 1 where id = it.id; end if;
  return public.balance(uid);
end $$;

create table if not exists public.subscriptions (
  user_id    uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  start      date not null default public.kst_today(),
  first      date not null,
  cyc        int  not null check (cyc in (1,2,3)),
  nut        boolean not null default false,
  can        boolean not null default false,
  price      int  not null,
  addr       text not null check (char_length(addr) <= 200),
  memo       text default '' check (char_length(memo) <= 100),
  name       text not null check (char_length(name) <= 30),
  phone      text not null check (char_length(phone) <= 20),   -- 가운데를 가린 번호만 저장
  paid_m     int  not null default 0,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- 구독 기간(3, 6, 12개월)과 화분 포함 여부 (예전 버전에서 업데이트할 때 칸 추가)
alter table public.subscriptions add column if not exists term int not null default 3;
alter table public.subscriptions add column if not exists pot boolean not null default true;
alter table public.subscriptions drop constraint if exists subscriptions_term_check;
alter table public.subscriptions add constraint subscriptions_term_check check (term in (3, 6, 12));

create or replace function public.on_subscribe() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.award(new.user_id, 'kit', '화분 키트 첫 구독', 1000);
  perform public.give_perk(new.user_id, 'kitbasic:' || new.start, '기본 화분 키트 (구독 시작)');
  return new;
end $$;
drop trigger if exists on_subscribe on public.subscriptions;
create trigger on_subscribe after insert on public.subscriptions
  for each row execute function public.on_subscribe();
-- 다시 구독할 때도 기본 화분 키트 지급 (첫 구독 1000점은 한 번만)
drop trigger if exists on_resubscribe on public.subscriptions;
create trigger on_resubscribe after update on public.subscriptions
  for each row when (not old.active and new.active) execute function public.on_subscribe();

-- 구독 시작 후 지난 달마다 100점 + 기간 보너스 (접속할 때 밀린 달까지 계산)
create or replace function public.sub_tick() returns void
language plpgsql security definer set search_path = public as $$
declare s public.subscriptions; n int; i int; k text;
begin
  select * into s from public.subscriptions where user_id = auth.uid() and active;
  if not found then return; end if;
  n := (extract(year from age(public.kst_today(), s.start)) * 12 + extract(month from age(public.kst_today(), s.start)))::int;
  k := s.start::text;
  for i in 1..n loop
    perform public.award(s.user_id, 'sub:' || k || ':' || i, '구독 ' || i || '개월째', 100);
    -- 1년 6개월부터 매달 200점, 2년부터는 매달 400점 추가
    if i >= 18 then
      perform public.award(s.user_id, 'subq:' || k || ':' || i, '구독 ' || i || '개월 보너스', case when i >= 24 then 400 else 200 end);
    end if;
  end loop;
  -- 구독 기간 실물 혜택
  if n >= 6  then perform public.give_perk(s.user_id, 'sub6a:' || k,  '식물원, 수목원 입장권 (구독 6개월)'); end if;
  if n >= 12 then perform public.give_perk(s.user_id, 'sub12a:' || k, '식물원, 수목원 입장권 (구독 1년)');
                  perform public.give_perk(s.user_id, 'sub12b:' || k, '배양토 리필팩 (구독 1년)'); end if;
  if n >= 18 then perform public.give_perk(s.user_id, 'sub18a:' || k, '배양토 리필팩 (구독 1년 6개월)');
                  perform public.give_perk(s.user_id, 'sub18b:' || k, '미니 삽 (구독 1년 6개월)');
                  perform public.give_perk(s.user_id, 'sub18c:' || k, '미니 물뿌리개 (구독 1년 6개월)'); end if;
  if n >= 24 then perform public.give_perk(s.user_id, 'sub24a:' || k, '보너스 씨앗/모종 (구독 2년)');
                  perform public.give_perk(s.user_id, 'sub24b:' || k, '1회 구독 무료 (구독 2년)'); end if;
  update public.subscriptions set paid_m = greatest(paid_m, n) where user_id = s.user_id;
end $$;

-- 회원은 구독의 금액, 시작일 등을 임의로 고칠 수 없음 (해지만 가능)
create or replace function public.guard_sub() returns trigger
language plpgsql as $$
declare nd date;
begin
  if not public.is_admin() then
    if tg_op = 'INSERT' then
      new.start := public.kst_today(); new.paid_m := 0; new.active := true;
      -- 기간별 가격 + 옵션(배송마다): 3개월 12,900(1회) / 6개월 24,000(2회) / 1년 43,200(4회), 배송은 3개월마다
      new.cyc := 3;
      new.price := case new.term when 12 then 43200 when 6 then 24000 else 12900 end
                 + (case when new.nut then 2000 else 0 end + case when new.can then 1500 else 0 end) * (new.term / 3);
    elsif not old.active and new.active then
      -- 해지했다가 다시 구독: 새 구독처럼 오늘부터 시작, 가격 다시 계산
      new.start := public.kst_today(); new.paid_m := 0; new.cyc := 3;
      new.price := case new.term when 12 then 43200 when 6 then 24000 else 12900 end
                 + (case when new.nut then 2000 else 0 end + case when new.can then 1500 else 0 end) * (new.term / 3);
    else
      new.start := old.start; new.paid_m := old.paid_m; new.price := old.price;
      new.cyc := old.cyc; new.nut := old.nut; new.can := old.can; new.first := old.first;
      new.term := old.term; new.pot := old.pot;
      -- 배송지는 배송 준비(다음 배송 2일 전)가 시작되기 전까지만 바꿀 수 있음
      if (new.addr, new.name, new.phone, coalesce(new.memo, '')) is distinct from (old.addr, old.name, old.phone, coalesce(old.memo, '')) then
        nd := old.first;
        while nd < public.kst_today() loop nd := (nd + make_interval(months => old.cyc))::date; end loop;
        if public.kst_today() >= nd - 2 then
          raise exception '배송 준비 중이라 지금은 배송지를 바꿀 수 없어요. 배송이 끝나면 다시 바꿀 수 있어요.';
        end if;
      end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists guard_sub on public.subscriptions;
create trigger guard_sub before insert or update on public.subscriptions
  for each row execute function public.guard_sub();

-- ---------------------------------------------------------------------
-- 6. 커뮤니티: 글, 댓글(답글 포함), 좋아요, 신고
-- ---------------------------------------------------------------------
create table if not exists public.posts (
  id         bigint generated always as identity primary key,
  user_id    uuid default auth.uid() references auth.users(id) on delete set null,
  nick       text not null default '',
  topic      text not null check (char_length(topic) <= 20),
  text       text not null check (char_length(text) between 1 and 500),
  img        text check (img is null or char_length(img) <= 200000),
  views      int  not null default 0,
  is_example boolean not null default false,
  hidden     boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.comments (
  id         bigint generated always as identity primary key,
  post_id    bigint not null references public.posts(id) on delete cascade,
  parent_id  bigint references public.comments(id) on delete cascade,   -- 답글이면 원 댓글
  user_id    uuid default auth.uid() references auth.users(id) on delete set null,
  nick       text not null default '',
  text       text not null check (char_length(text) between 1 and 200),
  hidden     boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.post_likes (
  post_id bigint references public.posts(id) on delete cascade,
  user_id uuid default auth.uid() references auth.users(id) on delete cascade,
  primary key (post_id, user_id)
);

create table if not exists public.reports (
  id          bigint generated always as identity primary key,
  reporter    uuid default auth.uid() references auth.users(id) on delete set null,
  target_type text not null check (target_type in ('post','comment')),
  target_id   bigint not null,
  reason      text default '' check (char_length(reason) <= 200),
  status      text not null default '대기' check (status in ('대기','처리 완료','문제 없음')),
  created_at  timestamptz not null default now()
);

-- 작성자 닉네임은 서버가 프로필에서 채움(남의 이름으로 못 쓰게)
create or replace function public.stamp_author() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then
    new.user_id := auth.uid();
    new.hidden := false;
    if tg_table_name = 'posts' then new.views := 0; new.is_example := false; end if;
  end if;
  if new.user_id is not null then
    select nick into new.nick from public.profiles where id = new.user_id;
  end if;
  return new;
end $$;
drop trigger if exists stamp_post on public.posts;
create trigger stamp_post before insert on public.posts
  for each row execute function public.stamp_author();
drop trigger if exists stamp_comment on public.comments;
create trigger stamp_comment before insert on public.comments
  for each row execute function public.stamp_author();

-- 회원이 글을 고칠 때는 본문, 주제, 사진만
create or replace function public.guard_post_update() returns trigger
language plpgsql as $$
begin
  if not public.is_admin() and coalesce(current_setting('pobi.bypass', true), '') <> 'on' then
    -- 탈퇴로 작성자가 지워질 때(NULL)는 허용
    if new.user_id is not null then new.user_id := old.user_id; end if;
    new.nick := case when new.user_id is null then new.nick else old.nick end; new.views := old.views;
    new.hidden := old.hidden; new.is_example := old.is_example; new.created_at := old.created_at;
  end if;
  return new;
end $$;
drop trigger if exists guard_post_update on public.posts;
create trigger guard_post_update before update on public.posts
  for each row execute function public.guard_post_update();

create or replace function public.guard_comment_update() returns trigger
language plpgsql as $$
begin
  if not public.is_admin() and coalesce(current_setting('pobi.bypass', true), '') <> 'on' then
    if new.user_id is not null then new.user_id := old.user_id; end if;
    new.nick := case when new.user_id is null then new.nick else old.nick end; new.post_id := old.post_id;
    new.parent_id := old.parent_id; new.hidden := old.hidden; new.created_at := old.created_at;
  end if;
  return new;
end $$;
drop trigger if exists guard_comment_update on public.comments;
create trigger guard_comment_update before update on public.comments
  for each row execute function public.guard_comment_update();

create or replace function public.on_post() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.user_id is not null and not new.is_example then
    perform public.award(new.user_id, 'firstpost', '첫 게시글', 100);
    if new.img is not null then perform public.quest_done(new.user_id, 'photo'); end if;
  end if;
  return new;
end $$;
drop trigger if exists on_post on public.posts;
create trigger on_post after insert on public.posts
  for each row execute function public.on_post();

create or replace function public.on_comment() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.user_id is null then return new; end if;
  if not exists (select 1 from public.point_ledger where user_id = new.user_id and key = 'firstcmt') then
    perform public.award(new.user_id, 'firstcmt', '첫 댓글 작성', 100);
  else
    perform public.award(new.user_id, 'cmt:' || new.id, '댓글 작성', 5);
  end if;
  perform public.quest_done(new.user_id, 'comment');
  return new;
end $$;
drop trigger if exists on_comment on public.comments;
create trigger on_comment after insert on public.comments
  for each row execute function public.on_comment();

-- 조회수 +1 (누구나)
-- 조회수: 같은 회원이 같은 글을 10분 안에 여러 번 열어도 1번만 셈
drop table if exists public.post_views;
create table public.post_views (
  post_id bigint references public.posts(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  last_at timestamptz not null default now(),
  primary key (post_id, user_id)
);
alter table public.post_views enable row level security;
drop function if exists public.view_post(bigint);
create or replace function public.view_post(pid bigint) returns void
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then return; end if;
  insert into public.post_views (post_id, user_id, last_at) values (pid, auth.uid(), now())
  on conflict (post_id, user_id) do update set last_at = now()
    where public.post_views.last_at < now() - interval '10 minutes';
  get diagnostics n = row_count;
  if n > 0 then
    perform set_config('pobi.bypass', 'on', true);  -- 글 수정 방지 장치가 조회수를 되돌리지 않게
    update public.posts set views = views + 1 where id = pid and not hidden;
    perform set_config('pobi.bypass', '', true);
  end if;
end $$;

-- 좋아요 수를 포함한 글 목록 (숨김 글 제외, 관리자는 전부)
-- likes_base: 예전 사이트에서 옮겨 온 글의 좋아요 수 (계정 없이 옮긴 몫)
alter table public.posts add column if not exists likes_base int not null default 0;
create or replace view public.post_feed with (security_invoker = true) as
  select p.id, p.user_id, p.nick, p.topic, p.text, p.img, p.views, p.is_example, p.hidden, p.created_at,
         ((select count(*) from public.post_likes l where l.post_id = p.id) + p.likes_base)::int as likes
  from public.posts p;

-- 작성자 등급 뱃지 (닉네임 옆 아이콘): 테마와 등급 번호만 공개 (1=알 ... 5=여왕벌)
-- 반환 칸이 바뀌어서(구독 단계 st 추가) 지우고 다시 만듦
drop function if exists public.badges(uuid[]);
create or replace function public.badges(uids uuid[]) returns table (id uuid, skin text, g int, st int)
language sql stable security definer set search_path = public as $$
  select pr.id, pr.skin,
         1 + (s.e >= 2000)::int + (s.e >= 5000)::int + (s.e >= 10000)::int + (s.e >= 25000)::int,
         -- 구독 단계: 0 처음 3개월, 1 6개월, 2 1년, 3 1년 6개월, 4 2년 이상 (구독 안 하면 null)
         case when sb.m is null then null else (sb.m >= 6)::int + (sb.m >= 12)::int + (sb.m >= 18)::int + (sb.m >= 24)::int end
  from public.profiles pr
  cross join lateral (select coalesce(sum(l.p), 0) as e from public.point_ledger l where l.user_id = pr.id) s
  left join lateral (select (extract(year from age(public.kst_today(), x.start)) * 12 + extract(month from age(public.kst_today(), x.start)))::int as m
                     from public.subscriptions x where x.user_id = pr.id and x.active) sb on true
  where pr.id = any(uids[1:500])
$$;
revoke execute on function public.badges(uuid[]) from public, anon;
grant execute on function public.badges(uuid[]) to authenticated;

-- ---------------------------------------------------------------------
-- 7. 이웃 지도: 공개한 화분 위치 (약 100m 단위로 흐리게, 닉네임 없음)
-- ---------------------------------------------------------------------
create or replace function public.public_pots() returns table (la double precision, ln double precision, pids int[])
language sql stable security definer set search_path = public as $$
  select round(pr.pos_la::numeric, 3)::double precision, round(pr.pos_ln::numeric, 3)::double precision,
         array_agg(distinct po.pid)
  from public.profiles pr join public.pots po on po.user_id = pr.id
  where pr.pos_public and not pr.banned and pr.pos_la is not null
    and (auth.uid() is null or pr.id <> auth.uid())
  group by pr.id, pr.pos_la, pr.pos_ln
$$;

-- ---------------------------------------------------------------------
-- 8. 회원 탈퇴 (본인 데이터 모두 삭제, 글과 댓글은 '탈퇴한 회원'으로 남음)
-- ---------------------------------------------------------------------
create or replace function public.delete_me() returns void
language plpgsql security definer set search_path = public, auth as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  perform set_config('pobi.bypass', 'on', true);
  update public.posts set nick = '탈퇴한 회원' where user_id = auth.uid();
  update public.comments set nick = '탈퇴한 회원' where user_id = auth.uid();
  delete from auth.users where id = auth.uid();
end $$;

-- ---------------------------------------------------------------------
-- 9. 관리자 전용 함수
-- ---------------------------------------------------------------------
create or replace function public.admin_users()
returns table (id uuid, email text, nick text, dong text, joined date, banned boolean,
               is_admin boolean, earned int, bal int, posts int, comments int, last_seen timestamptz)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  if not public.is_admin() then raise exception '관리자만 볼 수 있어요'; end if;
  return query
  select pr.id, u.email::text, pr.nick, pr.dong, pr.joined, pr.banned,
         exists (select 1 from public.user_roles r where r.user_id = pr.id and r.role = 'admin'),
         coalesce((select sum(p) from public.point_ledger l where l.user_id = pr.id), 0)::int,
         public.balance(pr.id),
         (select count(*) from public.posts p where p.user_id = pr.id)::int,
         (select count(*) from public.comments c where c.user_id = pr.id)::int,
         u.last_sign_in_at
  from public.profiles pr join auth.users u on u.id = pr.id
  order by pr.created_at desc;
end $$;

create or replace function public.admin_adjust(uid uuid, pts int, reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception '관리자만 할 수 있어요'; end if;
  if coalesce(trim(reason), '') = '' then raise exception '사유를 입력해 주세요'; end if;
  insert into public.point_ledger (user_id, key, why, p)
  values (uid, 'admin:' || gen_random_uuid(), '관리자 조정: ' || reason, pts);
end $$;

create or replace function public.admin_stats() returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
begin
  if not public.is_admin() then raise exception '관리자만 볼 수 있어요'; end if;
  return jsonb_build_object(
    'users',        (select count(*) from public.profiles),
    'users_today',  (select count(*) from public.profiles where joined = public.kst_today()),
    'att_today',    (select count(*) from public.attendance where d = public.kst_today()),
    'posts_week',   (select count(*) from public.posts where created_at > now() - interval '7 days' and not is_example),
    'comments_week',(select count(*) from public.comments where created_at > now() - interval '7 days'),
    'reports_open', (select count(*) from public.reports where status = '대기'),
    'logs_total',   (select count(*) from public.insect_logs),
    'pots_public',  (select count(*) from public.profiles where pos_public and pos_la is not null)
  );
end $$;

-- ---------------------------------------------------------------------
-- 10. 보안 규칙 (RLS)
-- ---------------------------------------------------------------------
alter table public.profiles      enable row level security;
alter table public.user_roles    enable row level security;
alter table public.point_ledger  enable row level security;
alter table public.pots          enable row level security;
alter table public.insect_logs   enable row level security;
alter table public.attendance    enable row level security;
alter table public.todo_logs     enable row level security;
alter table public.shop_items    enable row level security;
alter table public.orders        enable row level security;
alter table public.subscriptions enable row level security;
alter table public.posts         enable row level security;
alter table public.comments      enable row level security;
alter table public.post_likes    enable row level security;
alter table public.reports       enable row level security;
alter table public.perks         enable row level security;

do $$
declare r record;
begin
  -- 다시 실행할 때 기존 규칙을 지우고 새로 만듦
  for r in select policyname, tablename from pg_policies where schemaname = 'public' loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

-- 회원 정보: 본인과 관리자만
create policy "본인 프로필 보기"   on public.profiles for select using (id = auth.uid() or public.is_admin());
create policy "본인 프로필 수정"   on public.profiles for update using (id = auth.uid() or public.is_admin());

-- 역할: 본인 것 보기, 관리자만 변경
create policy "역할 보기"   on public.user_roles for select using (user_id = auth.uid() or public.is_admin());
create policy "역할 관리"   on public.user_roles for all using (public.is_admin()) with check (public.is_admin());

-- 점수 내역: 보기만 (적립은 서버 함수만)
create policy "점수 보기"   on public.point_ledger for select using (user_id = auth.uid() or public.is_admin());

-- 화분, 기록, 출석, 할 일: 본인 것만, 관리자는 보기와 삭제
do $$
declare t text;
begin
  foreach t in array array['insect_logs','attendance'] loop
    execute format('create policy "본인 보기" on public.%I for select using (user_id = auth.uid() or public.is_admin())', t);
    execute format('create policy "본인 추가" on public.%I for insert with check (user_id = auth.uid() and public.is_active())', t);
    execute format('create policy "본인 수정" on public.%I for update using (user_id = auth.uid()) with check (user_id = auth.uid())', t);
    execute format('create policy "본인 삭제" on public.%I for delete using (user_id = auth.uid() or public.is_admin())', t);
  end loop;
end $$;

-- 실물 혜택: 본인 보기, 관리자는 상태 변경
create policy "혜택 보기" on public.perks for select using (user_id = auth.uid() or public.is_admin());
create policy "혜택 관리" on public.perks for update using (public.is_admin());

-- 내 화분: 추가는 화분 키트 구독 중인 회원만
create policy "화분 보기" on public.pots for select using (user_id = auth.uid() or public.is_admin());
create policy "화분 추가" on public.pots for insert with check (user_id = auth.uid() and public.is_active()
  and exists (select 1 from public.subscriptions s where s.user_id = auth.uid() and s.active));
create policy "화분 수정" on public.pots for update using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "화분 삭제" on public.pots for delete using (user_id = auth.uid() or public.is_admin());

-- 오늘 할 일: 보기만 (체크는 서버가 행동을 보고 자동으로)
create policy "할 일 보기" on public.todo_logs for select using (user_id = auth.uid() or public.is_admin());

-- 상품: 누구나 보기, 관리자만 관리
create policy "상품 보기"   on public.shop_items for select using (true);
create policy "상품 관리"   on public.shop_items for all using (public.is_admin()) with check (public.is_admin());

-- 교환 내역: 본인 보기 (교환은 buy() 함수로만), 관리자는 상태 변경
create policy "교환 보기"   on public.orders for select using (user_id = auth.uid() or public.is_admin());
create policy "교환 관리"   on public.orders for update using (public.is_admin());

-- 구독: 본인과 관리자
create policy "구독 보기"   on public.subscriptions for select using (user_id = auth.uid() or public.is_admin());
create policy "구독 신청"   on public.subscriptions for insert with check (user_id = auth.uid() and public.is_active());
create policy "구독 변경"   on public.subscriptions for update using (user_id = auth.uid() or public.is_admin());

-- 글: 숨기지 않은 글은 로그인한 회원만 보기, 회원만 쓰기, 본인만 수정·삭제
create policy "글 보기"     on public.posts for select using (auth.uid() is not null and (not hidden or user_id = auth.uid() or public.is_admin()));
create policy "글 쓰기"     on public.posts for insert with check (auth.uid() is not null and public.is_active());
create policy "글 수정"     on public.posts for update using (user_id = auth.uid() or public.is_admin());
create policy "글 삭제"     on public.posts for delete using (user_id = auth.uid() or public.is_admin());

create policy "댓글 보기"   on public.comments for select using (auth.uid() is not null and (not hidden or user_id = auth.uid() or public.is_admin()));
create policy "댓글 쓰기"   on public.comments for insert with check (auth.uid() is not null and public.is_active());
create policy "댓글 수정"   on public.comments for update using (user_id = auth.uid() or public.is_admin());
create policy "댓글 삭제"   on public.comments for delete using (user_id = auth.uid() or public.is_admin());

create policy "좋아요 보기" on public.post_likes for select using (auth.uid() is not null);
create policy "좋아요 누르기" on public.post_likes for insert with check (user_id = auth.uid() and public.is_active());
create policy "좋아요 취소" on public.post_likes for delete using (user_id = auth.uid());

create policy "신고하기"     on public.reports for insert with check (auth.uid() is not null);
create policy "신고 보기"    on public.reports for select using (reporter = auth.uid() or public.is_admin());
create policy "신고 처리"    on public.reports for update using (public.is_admin());

-- 함수 실행 권한
grant execute on function public.buy(text), public.sub_tick(), public.delete_me(), public.my_quests(), public.water_auto(),
  public.admin_users(), public.admin_adjust(uuid,int,text), public.admin_stats() to authenticated;
revoke execute on function public.view_post(bigint) from public, anon;
grant execute on function public.view_post(bigint), public.public_pots(), public.is_admin(),
  public.balance(uuid), public.kst_today() to anon, authenticated;
revoke execute on function public.view_post(bigint) from anon;
revoke select on public.post_feed from anon;
grant select on public.post_feed to authenticated;

-- ---------------------------------------------------------------------
-- 11. 처음 보이는 예시 글 (한 번만 들어감, 관리자 페이지에서 지울 수 있음)
-- ---------------------------------------------------------------------
do $$
declare a bigint; b bigint;
begin
  if not exists (select 1 from public.posts where is_example) then
    alter table public.posts disable trigger stamp_post;
    alter table public.comments disable trigger stamp_comment;
    insert into public.posts (nick, topic, text, views, is_example) values ('벌맘(예시)', '곤충 방문 기록', '구절초에 호박벌이 오래 머물러요.', 42, true) returning id into a;
    insert into public.comments (post_id, nick, text) values (a, '옥상지기(예시)', '저도 봤어요!');
    insert into public.posts (nick, topic, text, views, is_example) values ('옥상지기(예시)', '관리 일지', '배초향은 물을 너무 자주 주면 시들어요.', 31, true);
    insert into public.posts (nick, topic, text, views, is_example) values ('새싹(예시)', '질문', '음지 베란다에서 잘 크는 식물 있나요?', 18, true) returning id into b;
    insert into public.comments (post_id, nick, text) values (b, '벌맘(예시)', '앵초를 추천해요');
    alter table public.posts enable trigger stamp_post;
    alter table public.comments enable trigger stamp_comment;
  end if;
end $$;

-- 끝! 관리자 지정은 admin.sql 안내를 따라 주세요.

-- ---------------------------------------------------------------------
-- 12. 화분 일지: 식물 기록 (본인만 볼 수 있음. 관리자도 볼 수 없음)
-- ---------------------------------------------------------------------
create table if not exists public.plant_logs (
  id         bigint generated always as identity primary key,
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  d          date not null default public.kst_today(),
  pot_id     bigint references public.pots(id) on delete set null,
  pn         text not null check (char_length(pn) <= 40),
  memo       text default '' check (char_length(memo) <= 300),
  img        text check (img is null or char_length(img) <= 300000),   -- 줄인 사진(약 640px)
  created_at timestamptz not null default now()
);
alter table public.plant_logs add column if not exists kind text not null default 'free';
alter table public.plant_logs drop constraint if exists plant_logs_kind_check;
alter table public.plant_logs add constraint plant_logs_kind_check check (kind in ('free','leaf','prune','soil','sun','flower'));
alter table public.plant_logs enable row level security;

create or replace function public.on_plant_log() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.d = public.kst_today() then
    perform public.quest_done(new.user_id, 'diary');
    if new.kind <> 'free' then perform public.quest_done(new.user_id, new.kind); end if;
  end if;
  return new;
end $$;
drop trigger if exists on_plant_log on public.plant_logs;
create trigger on_plant_log after insert on public.plant_logs
  for each row execute function public.on_plant_log();
drop policy if exists "본인 일지 보기" on public.plant_logs;
drop policy if exists "본인 일지 쓰기" on public.plant_logs;
drop policy if exists "본인 일지 수정" on public.plant_logs;
drop policy if exists "본인 일지 삭제" on public.plant_logs;
create policy "본인 일지 보기" on public.plant_logs for select using (user_id = auth.uid());
create policy "본인 일지 쓰기" on public.plant_logs for insert with check (user_id = auth.uid() and public.is_active() and d <= public.kst_today());
create policy "본인 일지 수정" on public.plant_logs for update using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "본인 일지 삭제" on public.plant_logs for delete using (user_id = auth.uid());

-- 새로 만든 함수와 권한을 사이트가 바로 알아보도록 API 캐시 새로고침
notify pgrst, 'reload schema';
