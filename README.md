# POBI 징검다리 노트 배포 안내

## 폴더 구성
- `index.html`: 사이트 본체
- `admin.html`: 관리자 페이지 (`사이트주소/admin`)
- `pobi-cloud.js`: Supabase 연결 설정 (프로젝트 주소, 공개 키)
- `supabase.js`: Supabase 연결 라이브러리
- `pobi-data.js`, `pobi-encyclopedia.js`, `pobi-photos.js`, `pobi-icons.js`: 식물, 백과사전, 사진, 아이콘 데이터
- `vercel.json`: Vercel 설정 (`admin.html`을 `/admin`으로도 열리게 함)
- `supabase/schema.sql`: 데이터베이스 설정 (한 번 실행)
- `supabase/admin.sql`: 관리자 지정

## 1. Supabase 설정
1. Supabase 대시보드 > SQL Editor > New query에 `supabase/schema.sql` 전체를 붙여 넣고 Run.
2. Authentication > Sign In / Providers > Email에서 **Confirm email** 설정을 고르기
   - 끄면: 가입하자마자 바로 로그인돼요. 수업 시연, 테스트에 편해요.
   - 켜면: 인증 메일을 눌러야 로그인돼요. 기본 메일 발송은 시간당 몇 통으로 제한돼 있어서, 실제 운영 때는 Authentication > Emails에서 SMTP를 연결하는 게 좋아요.
3. 배포 후 Authentication > URL Configuration
   - Site URL: 배포한 주소 (예: `https://pobi-bee-greenery.vercel.app`)
   - Redirect URLs: 같은 주소를 추가 (내 도메인을 쓰면 그 주소도 추가)

## 2. GitHub에 올리고 Vercel로 배포
1. GitHub에서 새 저장소를 만들고, 이 폴더의 파일을 전부 업로드 (Add file > Upload files).
2. Vercel > Add New > Project > 저장소 Import. Framework Preset은 **Other**, 빌드 설정은 비워 둔 채 Deploy.
   기존 `pobi-bee-greenery` 프로젝트를 쓰려면 그 프로젝트 Settings > Git에서 저장소를 새 것으로 연결.
3. 이후에는 GitHub에 파일을 올릴 때마다 자동으로 다시 배포돼요.

## 3. 관리자 지정
1. 배포한 사이트에서 내 이메일로 회원가입.
2. `supabase/admin.sql`의 이메일을 내 이메일로 바꿔 SQL Editor에서 Run.
3. 사이트 마이페이지에 **관리자 페이지** 버튼이 생겨요. `사이트주소/admin`으로 바로 들어가도 돼요.

## 주의
- `pobi-cloud.js`에는 공개 키(`sb_publishable_...`)만 넣어요. 비밀 키(`sb_secret_...`, `service_role`)는 절대 넣지 마세요.
- 기록은 관리자 페이지 > 기록 내보내기에서 CSV, JSON으로 내려받아 보관할 수 있어요.
- Supabase 무료 플랜은 한동안 접속이 없으면 프로젝트가 일시 정지될 수 있어요. 대시보드에서 다시 켜면 돼요.
