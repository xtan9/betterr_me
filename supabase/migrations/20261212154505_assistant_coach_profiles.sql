create table public.assistant_coach_profiles (
  user_id uuid not null references auth.users(id) on delete cascade,
  coach_id text not null check (coach_id in ('training','planning')),
  display_name text check (char_length(display_name) between 1 and 40 and display_name = btrim(display_name) and display_name !~ '[[:cntrl:]]'),
  avatar text not null check (
    avatar in ('yuan','jo','waves','glasses','smile')
    or (octet_length(avatar) <= 100000 and avatar ~ '^data:image/jpeg;base64,/9j/[A-Za-z0-9+/]+={0,2}$')
  ),
  revision uuid not null,
  primary key (user_id, coach_id)
);

alter table public.assistant_coach_profiles enable row level security;
revoke all on public.assistant_coach_profiles from public, anon, authenticated;
grant select, insert on public.assistant_coach_profiles to authenticated;
grant update(display_name, avatar, revision) on public.assistant_coach_profiles to authenticated;
create policy read_own on public.assistant_coach_profiles for select to authenticated using (user_id = (select auth.uid()));
create policy insert_own on public.assistant_coach_profiles for insert to authenticated with check (user_id = (select auth.uid()));
create policy update_own on public.assistant_coach_profiles for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
